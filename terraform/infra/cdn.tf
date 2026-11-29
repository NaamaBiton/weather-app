# CloudFront in front of the node: HTTPS for users (free *.cloudfront.net certificate),
# AWS Shield Standard DDoS protection, and the node is only reachable through it.

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled" # always fresh weather data
}

data "aws_cloudfront_origin_request_policy" "all_viewer" {
  name = "Managed-AllViewerExceptHostHeader"
}

data "aws_cloudfront_response_headers_policy" "security" {
  name = "Managed-SecurityHeadersPolicy" # adds HSTS etc.
}

resource "aws_cloudfront_distribution" "main" {
  enabled         = true
  comment         = var.name
  web_acl_id      = aws_wafv2_web_acl.main.arn # AWS WAF (waf.tf)
  price_class     = "PriceClass_100"           # US/EU edge locations only (cheapest)
  http_version    = "http2and3"
  is_ipv6_enabled = true

  origin {
    origin_id   = "k3s"
    domain_name = aws_eip.node.public_dns
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  default_cache_behavior {
    target_origin_id           = "k3s"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"] # read-only app
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id   = data.aws_cloudfront_origin_request_policy.all_viewer.id
    response_headers_policy_id = data.aws_cloudfront_response_headers_policy.security.id
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}
