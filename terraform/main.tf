data "aws_ami" "lab1" {
  owners      = ["self"]
  most_recent = true

  filter {
    name   = "name"
    values = ["gim-bank-tracker-base-*"]
  }

  filter {
    name   = "state"
    values = ["available"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

data "aws_ami" "lab2_database" {
  owners      = ["self"]
  most_recent = true

  filter {
    name   = "name"
    values = ["lab2-galera-*"]
  }

  filter {
    name   = "state"
    values = ["available"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}
