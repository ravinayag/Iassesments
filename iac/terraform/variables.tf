terraform {
  required_version = ">= 1.6.0"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
  # backend "azurerm" { ... }   # remote state in real use
}

provider "azurerm" {
  features {}
}

data "azurerm_client_config" "current" {}