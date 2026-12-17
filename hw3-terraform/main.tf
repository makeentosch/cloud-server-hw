terraform {
  required_version = ">= 1.5.0"

  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = "= 0.140.1"
    }
  }
}

provider "yandex" {}

locals {
  prefix = "ipiris08"
  zone   = "ru-central1-d"
  vm     = "${local.prefix}-docker-engine"
  key    = "~/.ssh/${local.vm}"
  ip     = yandex_compute_instance.bookstore.network_interface[0].nat_ip_address
}

resource "yandex_vpc_network" "network" {
  name = "${local.prefix}-network"
}

resource "yandex_vpc_subnet" "subnet" {
  name           = "${local.prefix}-subnet"
  zone           = local.zone
  network_id     = yandex_vpc_network.network.id
  v4_cidr_blocks = ["192.168.10.0/24"]
}

resource "yandex_compute_instance" "bookstore" {
  name        = local.vm
  hostname    = local.vm
  zone        = local.zone
  platform_id = "standard-v3"

  resources {
    cores         = 2
    core_fraction = 20
    memory        = 8
  }

  scheduling_policy {
    preemptible = true
  }

  boot_disk {
    auto_delete = true
    initialize_params {
      name     = "${local.vm}-boot-disk"
      image_id = "fd8img6ltcsjo3hb6ue6"
      type     = "network-ssd"
      size     = 25
    }
  }

  network_interface {
    subnet_id = yandex_vpc_subnet.subnet.id
    nat       = true
  }

  metadata = {
    docker-compose = file("${path.module}/docker-compose.yaml")
    user-data = join("\n", ["#cloud-config", yamlencode({
      users = [{
        name                = "yc-user"
        sudo                = "ALL=(ALL) NOPASSWD:ALL"
        shell               = "/bin/bash"
        ssh_authorized_keys = [trimspace(file(pathexpand("${local.key}.pub")))]
      }]
    })])
  }
}

output "ssh" {
  value = "ssh -i ${local.key} yc-user@${local.ip}"
}

output "url" {
  value = "http://${local.ip}:8080"
}
