#!/usr/bin/env -S just --justfile

import 'just/common.just'
import 'just/sops/vaults.just'
import 'just/check/lint.just'

set default-list

# Check Bun workspaces and maintain their Nix dependency cache
mod bun 'just/bun/bun.just'
# Run repository validation and formatting checks
mod check 'just/check/check.just'
# Inspect and maintain installer-managed Determinate Nix
mod determinate 'just/determinate/determinate.just'
# Format the checkout or rerun a recipe on changes
mod dev 'just/dev/dev.just'
# Preview, activate, and reconcile workstation dotfiles
mod dotfiles 'just/dotfiles/dotfiles.just'
# Validate GitHub Actions workflows
mod github 'just/github/github.just'
# Build, check, activate, and prune Hjem generations
mod hjem 'just/hjem/hjem.just'
# Check the Homebrew bundle
mod homebrew 'just/homebrew/homebrew.just'
# Format and check Just recipes
mod just 'just/just/just.just'
# Install Nix, update inputs, and run flake checks
mod nix 'just/nix/nix.just'
# Edit, validate, and deploy encrypted records
mod records 'just/records/records.just'
# Validate Renovate configuration and dependency extraction
mod renovate 'just/renovate/renovate.just'
# Bootstrap, provision, and update the workstation
mod setup 'just/setup/setup.just'
# Validate SOPS vaults and refresh their recipients
mod sops 'just/sops/sops.just'
# Generate, build, and stage Linux boot images
mod spectrum 'just/spectrum/spectrum.just'
# Check workflow prerequisites and maintain the host
mod system 'just/system/system.just'

alias a := dotfiles::apply
# Keep the activation shortcut documented in AGENTS.md
alias apply := dotfiles::apply
[linux]
alias build := spectrum::build
alias c := check
alias cf := check::format
alias ck := check
alias diff := dotfiles::diff
alias f := dev::fmt
alias l := check::lint
alias nx := nix
[linux]
alias r := system::reboot
alias s := setup::run
alias up := setup::update
[linux]
alias validate := spectrum::validate
alias w := dev::watch
