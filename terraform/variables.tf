variable "pve_api_token" {
  type      = string
  sensitive = true
}

variable "api_endpoint" {
  type      = string
  sensitive = false
}

variable "var_username" {
  type      = string
  sensitive = false
}

variable "var_key" {
  type      = list(string)
  sensitive = true
}

variable "pve_password" {
  type      = string
  sensitive = true
}