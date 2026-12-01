locals {
  backend_config_name = "reducto-backendconfig"
}

resource "kubectl_manifest" "namespace" {
  yaml_body = <<-EOT
    apiVersion: v1
    kind: Namespace
    metadata:
      name: reducto
    EOT
}

resource "kubectl_manifest" "backend_config" {
  yaml_body = <<-EOT
    apiVersion: cloud.google.com/v1
    kind: BackendConfig
    metadata:
      namespace: ${kubectl_manifest.namespace.name}
      name: ${local.backend_config_name}
    spec:
      timeoutSec: 900
      connectionDraining:
        drainingTimeoutSec: 300
    EOT
}

resource "helm_release" "reducto" {
  namespace        = kubectl_manifest.namespace.name
  name             = "reducto"
  create_namespace = false

  repository_username = var.reducto_helm_repo_username
  repository_password = var.reducto_helm_repo_password

  chart   = var.reducto_helm_chart_oci
  version = var.reducto_helm_chart_version
  wait    = true
  timeout = var.helm_release_timeout

  values = concat(
    [
      file("${path.module}/values/reducto.yaml"),
      var.datadog_api_key != "" ? yamlencode(local.otel_env_vars) : "",
      yamlencode({
        # Chart 1.12.6 feature-detects PreferSameZone/PreferClose, but
        # managed control planes in the 1.31-1.33 range accept PreferClose
        # while PreferSameZone requires newer API versions. Keep the
        # portable value explicit; feature detection remains available when
        # this key is unset.
        dnsConfigNoAAAA        = false
        setTrafficDistribution = "PreferClose"
        http = {
          service = {
            annotations = {
              "cloud.google.com/backend-config" = jsonencode({ ports = { "80" = local.backend_config_name } })
            }
          }
        }
        ingress = {
          host = var.reducto_host
        }
        # Chart 1.12.6 contains queue worker templates, but the legacy
        # baseline keeps them disabled until a deployment explicitly opts in.
        streaqWorkerDefaults = {
          enabled = false
        }
        streaqWorkers = {}
        # Keep the credentials JSON out of Deployment and Pod specs on charts
        # with secretEnv (1.12.2+). Older charts ignore secretEnv, so they keep
        # receiving it as a plain env var.
        secretEnv = local.chart_supports_secret_env ? {
          create = true
          stringData = {
            GOOGLE_APPLICATION_CREDENTIALS = local.service_account_key_json
          }
        } : { create = false, stringData = {} }
        env = merge(local.chart_supports_secret_env ? {} : {
          GOOGLE_APPLICATION_CREDENTIALS = local.service_account_key_json
          }, {
          GCP_PROJECT_ID        = var.project_id
          GCP_REGION            = var.region
          GCP_API_KEY           = google_apikeys_key.vision.key_string
          GCP_ACCESS_KEY_ID     = google_storage_hmac_key.s3_compatible_key.access_id
          GCP_SECRET_ACCESS_KEY = google_storage_hmac_key.s3_compatible_key.secret
          BUCKET                = google_storage_bucket.private_bucket.name
          DATABASE_URL          = local.database_url
          }, local.managed_redis_consumed ? {
          REDIS_URL = local.redis_url
        } : {})
        redis = merge(
          { enabled = false },
          local.managed_redis_consumed ? {
            tls = {
              existingSecret = "reducto-redis-ca"
              key            = "ca.crt"
              mountPath      = "/etc/reducto/redis-tls/ca.crt"
              checksum       = sha256(local.managed_redis_ca_cert)
            }
          } : {},
        )
      })
    ],
    [for values_path in var.reducto_extra_values_files : file(values_path)],
  )

  depends_on = [
    module.gke,
    google_storage_bucket.private_bucket,
    module.network,
    helm_release.keda,
    kubectl_manifest.backend_config,
    kubectl_manifest.redis_ca,
    google_redis_instance.reducto,
  ]
}
