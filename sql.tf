# Keep the legacy generator (address, length, and character set) so an existing
# deployment's Cloud SQL password is unchanged on upgrade. The moved block adopts
# the legacy uncounted address; database_password overrides it when supplied.
resource "random_string" "db_password" {
  count = var.database_password == null ? 1 : 0

  length  = 16
  special = false
  upper   = true
  lower   = true
  numeric = true
}

moved {
  from = random_string.db_password
  to   = random_string.db_password[0]
}

resource "random_string" "db_name_suffix" {
  length  = 4
  special = false
  lower   = true
  upper   = false
}

module "pg" {
  source  = "terraform-google-modules/sql-db/google//modules/postgresql"
  version = "~> 26.0"

  name                 = "reducto-db-${random_string.db_name_suffix.result}"
  random_instance_name = false
  project_id           = var.project_id
  database_version     = "POSTGRES_16"
  region               = var.region


  tier                            = var.db_tier
  availability_type               = var.db_availability_type
  maintenance_window_day          = 7
  maintenance_window_hour         = 12
  maintenance_window_update_track = "stable"
  edition                         = "ENTERPRISE"

  use_autokey         = false
  deletion_protection = var.deletion_protection

  ip_configuration = {
    ipv4_enabled       = false
    ssl_mode           = "ENCRYPTED_ONLY"
    private_network    = module.network.network_self_link
    allocated_ip_range = null
  }

  backup_configuration = {
    enabled = false
  }

  db_name               = local.db_name
  db_charset            = "UTF8"
  db_collation          = "en_US.UTF8"
  disk_size             = 20
  disk_autoresize       = true
  disk_autoresize_limit = 100

  user_name     = local.db_user
  user_password = local.db_password

  depends_on = [module.private_service_access]
}


locals {
  db_name     = "reducto"
  db_user     = "reducto"
  db_password = coalesce(var.database_password, try(random_string.db_password[0].result, null))
  # Percent-encode the password: a supplied database_password may contain URI
  # syntax. Generated passwords are alphanumeric, so their URL is unchanged.
  database_url = "postgresql://${local.db_user}:${replace(urlencode(local.db_password), "+", "%20")}@${module.pg.private_ip_address}:5432/${local.db_name}"
}
