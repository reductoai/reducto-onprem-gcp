resource "google_redis_instance" "reducto" {
  count = var.enable_managed_redis ? 1 : 0

  project            = var.project_id
  region             = var.region
  name               = "${var.cluster_name}-redis"
  display_name       = "Reducto managed Redis"
  tier               = var.managed_redis_tier
  memory_size_gb     = var.managed_redis_memory_size_gb
  redis_version      = var.managed_redis_version
  auth_enabled       = true
  authorized_network = module.network.network_self_link
  connect_mode       = "PRIVATE_SERVICE_ACCESS"
  redis_configs = {
    "maxmemory-policy" = "noeviction"
  }

  transit_encryption_mode = "SERVER_AUTHENTICATION"

  lifecycle {
    precondition {
      condition     = !local.managed_redis_consumed || local.chart_supports_redis_ca
      error_message = "Chart ${var.reducto_helm_chart_version} is older than 1.12.3 or not a MAJOR.MINOR.PATCH version, so it does not render the Redis CA mount. Pin a newer chart release or set mount_managed_redis_ca=false."
    }
  }

  depends_on = [
    google_project_service.services,
    module.private_service_access,
  ]
}

locals {
  # Compare MAJOR.MINOR.PATCH only (1.12.20-3 counts as 1.12.20); an
  # unparseable version fails closed. Same rule as onprem-infra.
  chart_version_parts = try([for p in regex("^(\\d+)\\.(\\d+)\\.(\\d+)", var.reducto_helm_chart_version) : tonumber(p)], null)
  chart_version_num   = local.chart_version_parts == null ? 0 : local.chart_version_parts[0] * 1000000 + local.chart_version_parts[1] * 1000 + local.chart_version_parts[2]
  # Chart 1.12.3 is the first release that renders redis.tls.* mounts.
  chart_supports_redis_ca = local.chart_version_num >= 1012003
  # Chart 1.12.2 is the first release with secretEnv; older charts drop it.
  chart_supports_secret_env = local.chart_version_num >= 1012002
  mount_managed_redis_ca    = coalesce(var.mount_managed_redis_ca, local.chart_supports_redis_ca)
  managed_redis_consumed    = var.enable_managed_redis && local.mount_managed_redis_ca

  # Memorystore can advertise more than one CA during a rotation; trusting every
  # advertised certificate keeps old and new anchors valid across the overlap.
  managed_redis_ca_cert = local.managed_redis_consumed ? join(
    "\n",
    [for ca in google_redis_instance.reducto[0].server_ca_certs : ca.cert],
  ) : null

  redis_url = local.managed_redis_consumed ? sensitive(format(
    "rediss://default:%s@%s:%d",
    urlencode(google_redis_instance.reducto[0].auth_string),
    google_redis_instance.reducto[0].host,
    google_redis_instance.reducto[0].port,
  )) : null
}

resource "kubectl_manifest" "redis_ca" {
  count = local.managed_redis_consumed ? 1 : 0

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Secret"
    metadata = {
      name      = "reducto-redis-ca"
      namespace = kubectl_manifest.namespace.name
    }
    type = "Opaque"
    stringData = {
      "ca.crt" = local.managed_redis_ca_cert
    }
  })

  depends_on = [kubectl_manifest.namespace]
}
