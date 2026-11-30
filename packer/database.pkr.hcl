packer {
  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = ">= 1.8.2, < 2.0.0"
    }
  }
}

variable "aws_region" {
  type = string
}

variable "aws_profile" {
  type = string
}

variable "ssh_cidr" {
  type = string
}

source "amazon-ebs" "database" {
  region        = var.aws_region
  profile       = var.aws_profile
  instance_type = "t3.small"
  ssh_username  = "ubuntu"

  ami_name                              = "lab2-galera-{{timestamp}}"
  associate_public_ip_address           = true
  temporary_security_group_source_cidrs = [var.ssh_cidr]

  source_ami_filter {
    filters = {
      name         = "gim-bank-tracker-base-*"
      state        = "available"
      architecture = "x86_64"
    }
    owners      = ["self"]
    most_recent = true
  }
}

build {
  sources = ["source.amazon-ebs.database"]

  provisioner "shell" {
    script          = "${path.root}/install-database.sh"
    execute_command = "sudo -n bash '{{ .Path }}'"
  }

  provisioner "shell" {
    inline = ["sudo -n cloud-init clean --logs --machine-id"]
  }
}
