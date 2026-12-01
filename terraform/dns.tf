# =========================== HTTPS CERTIFICATE (only if domain_name is set) ===========================
locals {
  dns_enabled = var.domain_name != ""
  app_fqdn    = "${var.app_subdomain}.${var.domain_name}"
}

# Your existing public hosted zone in Route 53
data "aws_route53_zone" "this" {
  count        = local.dns_enabled ? 1 : 0
  name         = var.domain_name
  private_zone = false
}

# Free public TLS certificate from AWS Certificate Manager for app.<domain>
resource "aws_acm_certificate" "app" {
  for_each          = local.dns_enabled ? toset([local.app_fqdn]) : toset([])
  domain_name       = each.value
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# ACM proves you own the domain by checking a special DNS record, created here automatically
resource "aws_route53_record" "cert_validation" {
  for_each = {
    for dvo in flatten([for c in aws_acm_certificate.app : c.domain_validation_options]) :
    dvo.domain_name => dvo
  }

  zone_id         = data.aws_route53_zone.this[0].zone_id
  name            = each.value.resource_record_name
  type            = each.value.resource_record_type
  records         = [each.value.resource_record_value]
  ttl             = 60
  allow_overwrite = true
}

# Wait until the certificate is ISSUED, so the load balancer controller can find and use it
resource "aws_acm_certificate_validation" "app" {
  for_each                = aws_acm_certificate.app
  certificate_arn         = each.value.arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}
