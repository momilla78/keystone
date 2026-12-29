# Backend blocks cannot read variables: replace the bucket name with the one
# created by bootstrap/, or pass it with `terraform init -backend-config=...`.
terraform {
  backend "s3" {
    bucket         = "example-terraform-state-org"
    key            = "org/terraform.tfstate"
    region         = "eu-central-1"
    dynamodb_table = "terraform-state-lock-org"
    use_lockfile   = true
    encrypt        = true
  }
}
