# Red: VPC con cuatro capas de subredes en dos zonas de disponibilidad.
#
#   pública     → NAT Gateway (salida a Internet de la capa de aplicación)
#   aplicación  → ALB interno y tareas ECS de la API (salida sólo vía NAT)
#   datos       → RDS (fase 3); SIN ruta a Internet
#   ml          → SageMaker (MLOps); SIN ruta a Internet, sólo endpoints privados
#
# No hay ninguna IP pública para la API: CloudFront llega al ALB interno por
# un "VPC origin" (red privada de AWS).

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)

  # Subredes por capa y zona. La de aplicación es /23 (más IPs para tareas y workers):
  #   pública 10.20.0.0/24 · 10.20.1.0/24      aplicación 10.20.10.0/23 · 10.20.12.0/23
  #   datos   10.20.20.0/24 · 10.20.21.0/24    ml         10.20.30.0/24 · 10.20.31.0/24
  tiers = {
    public = { newbits = 8, netnums = [0, 1] }
    app    = { newbits = 7, netnums = [5, 6] }
    data   = { newbits = 8, netnums = [20, 21] }
    ml     = { newbits = 8, netnums = [30, 31] }
  }
}

resource "aws_vpc" "this" {
  cidr_block           = var.cidr_block
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = "${var.name}-vpc" }
}

# Exige el IGW: CloudFront VPC origins requieren que la VPC tenga uno.
resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name}-igw" }
}

resource "aws_subnet" "this" {
  for_each = {
    for pair in setproduct(keys(local.tiers), range(2)) :
    "${pair[0]}-${pair[1]}" => { tier = pair[0], az_index = pair[1] }
  }

  vpc_id            = aws_vpc.this.id
  availability_zone = local.azs[each.value.az_index]
  cidr_block = cidrsubnet(
    var.cidr_block,
    local.tiers[each.value.tier].newbits,
    local.tiers[each.value.tier].netnums[each.value.az_index],
  )
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.name}-${each.value.tier}-${local.azs[each.value.az_index]}"
    Tier = each.value.tier
  }
}

locals {
  subnet_ids = {
    for tier in keys(local.tiers) :
    tier => [for i in range(2) : aws_subnet.this["${tier}-${i}"].id]
  }
}

# ---------- Capa pública ----------
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name}-rt-public" }
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  for_each       = toset(["0", "1"])
  subnet_id      = local.subnet_ids.public[tonumber(each.key)]
  route_table_id = aws_route_table.public.id
}

# Un solo NAT en dev (ahorro); en prod, uno por zona (var.nat_per_az).
resource "aws_eip" "nat" {
  count  = var.enable_nat ? (var.nat_per_az ? 2 : 1) : 0
  domain = "vpc"
  tags   = { Name = "${var.name}-nat-eip-${count.index}" }
}

resource "aws_nat_gateway" "this" {
  count         = length(aws_eip.nat)
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = local.subnet_ids.public[count.index]
  tags          = { Name = "${var.name}-nat-${count.index}" }
  depends_on    = [aws_internet_gateway.this]
}

# ---------- Capa de aplicación: salida sólo vía NAT ----------
resource "aws_route_table" "app" {
  count  = 2
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name}-rt-app-${count.index}" }
}

resource "aws_route" "app_nat" {
  count                  = var.enable_nat ? 2 : 0
  route_table_id         = aws_route_table.app[count.index].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this[var.nat_per_az ? count.index : 0].id
}

resource "aws_route_table_association" "app" {
  count          = 2
  subnet_id      = local.subnet_ids.app[count.index]
  route_table_id = aws_route_table.app[count.index].id
}

# ---------- Capas de datos y ML: sin ninguna ruta a Internet ----------
resource "aws_route_table" "isolated" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name}-rt-isolated" }
}

resource "aws_route_table_association" "isolated" {
  for_each       = { for i, id in concat(local.subnet_ids.data, local.subnet_ids.ml) : tostring(i) => id }
  subnet_id      = each.value
  route_table_id = aws_route_table.isolated.id
}

# Endpoint de puerta de enlace para S3 (gratuito): S3 sin pasar por Internet.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = concat(aws_route_table.app[*].id, [aws_route_table.isolated.id])
  tags              = { Name = "${var.name}-vpce-s3" }
}

# El grupo de seguridad por defecto no permite nada.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name}-default-deny" }
}

# ---------- VPC Flow Logs ----------
resource "aws_cloudwatch_log_group" "flow" {
  name              = "/vpc/${var.name}/flow-logs"
  retention_in_days = var.flow_log_retention_days
}

data "aws_iam_policy_document" "flow_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "flow" {
  name               = "${var.name}-vpc-flow-logs"
  assume_role_policy = data.aws_iam_policy_document.flow_assume.json
}

data "aws_iam_policy_document" "flow" {
  statement {
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]
    resources = ["${aws_cloudwatch_log_group.flow.arn}:*"]
  }
}

resource "aws_iam_role_policy" "flow" {
  role   = aws_iam_role.flow.id
  policy = data.aws_iam_policy_document.flow.json
}

resource "aws_flow_log" "this" {
  vpc_id               = aws_vpc.this.id
  traffic_type         = "REJECT"
  log_destination_type = "cloud-watch-logs"
  log_destination      = aws_cloudwatch_log_group.flow.arn
  iam_role_arn         = aws_iam_role.flow.arn
}
