variable "aws_region" {
  description = "AWS region. should match the AMI"
  type        = string
  default     = "eu-north-1"
}

variable "aws_profile" {
  description = "AWS CLI profile used for this lab."
  type        = string
  default     = "taltech"
}

variable "project_name" {
  description = "Prefix and Project tag for Lab2 resources."
  type        = string
  default     = "lab2"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,19}$", var.project_name))
    error_message = "Use 2-20 lowercase letters, numbers or hyphens, starting with a letter."
  }
}

variable "instance_type" {
  description = "EC2 instance type for the test server."
  type        = string
  default     = "t3.small"
}

variable "ssh_cidr" {
  description = "Your public IPv4 address with /32, set in terraform.tfvars."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.ssh_cidr)) && can(regex("/32$", var.ssh_cidr))
    error_message = "Set ssh_cidr to your public IPv4 address followed by /32."
  }
}
