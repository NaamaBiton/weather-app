# AWS WAF in front of CloudFront: filters requests before they ever reach the node.
#
#   1. rate limit per IP          floods / scraping / brute force  -> 429
#   2. IP reputation list         sources AWS has seen attacking
#   3. Common rule set            OWASP-style attacks (XSS, path traversal, bad bots, ...)
#   4. Known bad inputs           exploit payloads (e.g. Log4Shell)
#   5. SQL injection              SQLi patterns in query strings, headers, body
#
# Rollout: var.waf_block = false -> rules only COUNT matches (nothing is blocked), so we can check
# for false positives against the real app first; then set it to true to block.

variable "waf_block" {
  description = "false = count only (observe), true = block matching requests"
  type        = bool
  # Ran in count mode first (2026-11-29): attack tests matched, real app traffic produced
  # zero false positives -> blocking enabled.
  default = true
}

variable "waf_rate_limit" {
  description = "Max requests per IP per 5 minutes (a real visitor makes ~5-20)"
  type        = number
  default     = 500
}

locals {
  waf_managed_rules = [
    { name = "AWSManagedRulesAmazonIpReputationList", priority = 10 },
    { name = "AWSManagedRulesCommonRuleSet", priority = 20 },
    { name = "AWSManagedRulesKnownBadInputsRuleSet", priority = 30 },
    # Not in the Common rule set (found by testing). The API itself only uses parameterized
    # queries and integer IDs - this is defense in depth.
    { name = "AWSManagedRulesSQLiRuleSet", priority = 40 },
  ]
}

resource "aws_wafv2_web_acl" "main" {
  provider    = aws.us_east_1
  name        = "${var.name}-cloudfront"
  description = "Protects the weather app CloudFront distribution"
  scope       = "CLOUDFRONT"

  default_action {
    allow {}
  }

  rule {
    name     = "rate-limit-per-ip"
    priority = 1
    action {
      dynamic "count" {
        for_each = var.waf_block ? [] : [1]
        content {}
      }
      dynamic "block" {
        for_each = var.waf_block ? [1] : []
        content {
          custom_response {
            response_code = 429 # "Too Many Requests" is clearer than a generic 403
          }
        }
      }
    }
    statement {
      rate_based_statement {
        limit                 = var.waf_rate_limit
        evaluation_window_sec = 300
        aggregate_key_type    = "IP" # the viewer's IP (WAF on CloudFront sees the real client)
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rate-limit-per-ip"
      sampled_requests_enabled   = true
    }
  }

  dynamic "rule" {
    for_each = local.waf_managed_rules
    content {
      name     = rule.value.name
      priority = rule.value.priority
      override_action {
        dynamic "count" { # observe only
          for_each = var.waf_block ? [] : [1]
          content {}
        }
        dynamic "none" { # "none" = use the rule group's own actions (block)
          for_each = var.waf_block ? [1] : []
          content {}
        }
      }
      statement {
        managed_rule_group_statement {
          vendor_name = "AWS"
          name        = rule.value.name
        }
      }
      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name                = rule.value.name
        sampled_requests_enabled   = true
      }
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name}-waf"
    sampled_requests_enabled   = true
  }
}

output "waf_mode" {
  value = var.waf_block ? "BLOCK" : "COUNT (observe only)"
}
