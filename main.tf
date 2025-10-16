##############################################
# Terraform Settings
##############################################
terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 3.0.0"
    }
    databricks = {
      source  = "databricks/databricks"
      version = ">= 1.0.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.0.0"
    }
    time = {
      source  = "hashicorp/time"
      version = ">= 0.9.0"
    }
  }
  required_version = ">= 1.1.0"
}

provider "azurerm" {
  features {}
  subscription_id = "281a62ca-f7a7-45c1-91da-1ac86fb01947"
  tenant_id       = "df7f18a7-93a9-4311-b9c5-8186142d5c45"
}

##############################################
# 1️⃣ Resource Group
##############################################
resource "azurerm_resource_group" "rg" {
  name     = "rg-dbx-demo"
  location = "eastus"
}

##############################################
# 2️⃣ Storage Account + Container
##############################################
resource "random_id" "suffix" {
  byte_length = 3
}

resource "azurerm_storage_account" "sa" {
  name                     = "stadbxdemo${random_id.suffix.hex}"
  resource_group_name      = azurerm_resource_group.rg.name
  location                 = azurerm_resource_group.rg.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  is_hns_enabled           = true

  # ✅ Networking fix: allow Databricks access
  network_rules {
    default_action = "Allow"
    bypass         = ["AzureServices"]
  }
}

resource "azurerm_storage_container" "container" {
  name                  = "data"
  storage_account_name  = azurerm_storage_account.sa.name
  container_access_type = "private"
}

##############################################
# 3️⃣ Databricks Workspace
##############################################
resource "azurerm_databricks_workspace" "workspace" {
  name                = "adb-demo-ws"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  sku                 = "premium"
}

##############################################
# 4️⃣ Databricks Provider
##############################################
provider "databricks" {
  azure_workspace_resource_id = azurerm_databricks_workspace.workspace.id
}

##############################################
# 5️⃣ Databricks Access Connector
##############################################
resource "azurerm_databricks_access_connector" "ac" {
  name                = "adb-access-connector"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location

  identity {
    type = "SystemAssigned"
  }
}

##############################################
# 6️⃣ Give Access Connector permissions on Storage
##############################################
resource "azurerm_role_assignment" "connector_blob" {
  scope                = azurerm_storage_account.sa.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_databricks_access_connector.ac.identity[0].principal_id
}

##############################################
# 7️⃣ Wait for Role Propagation (important)
##############################################
resource "time_sleep" "wait_for_role" {
  depends_on      = [azurerm_role_assignment.connector_blob]
  create_duration = "90s"
}

##############################################
# 8️⃣ Databricks Unity Catalog setup
##############################################
resource "databricks_storage_credential" "demo_cred" {
  name = "demo_cred"

  azure_managed_identity {
    access_connector_id = azurerm_databricks_access_connector.ac.id
  }

  comment    = "Use Azure Access Connector for catalog storage"
  depends_on = [time_sleep.wait_for_role]
}

resource "databricks_external_location" "demo_location" {
  name            = "demo_location"
  url             = "abfss://data@${azurerm_storage_account.sa.name}.dfs.core.windows.net/"
  credential_name = databricks_storage_credential.demo_cred.name
  comment         = "External location for demo catalog"
  depends_on      = [databricks_storage_credential.demo_cred]
}

resource "databricks_catalog" "demo_catalog" {
  name         = "demo_catalog"
  comment      = "Simple demo catalog"
  storage_root = databricks_external_location.demo_location.url
  owner        = "users"
  depends_on   = [databricks_external_location.demo_location]
}

resource "databricks_schema" "demo_schema" {
  name         = "demo_schema"
  catalog_name = databricks_catalog.demo_catalog.name
  comment      = "Simple demo schema"
  depends_on   = [databricks_catalog.demo_catalog]
}
