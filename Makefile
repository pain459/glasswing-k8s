# Glasswing k8s — common ops
# Usage: make <target> [MODEL=<model-id>]
#
# Model switching (single GPU: only the resident model is loaded at a time).
# Registered gateway models: qwen4-35b-a3b-gsq-iq3xxs-uncensored, muse-glimmer-1.5-30b-iq3xxs

SHELL := /bin/bash
MODEL ?=

.PHONY: help ninfer-status ninfer-list ninfer-switch db-grants db-grants-fix

help: ## Show this help
	@echo "Targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  %-18s %s\n", $$1, $$2}'
	@echo
	@echo "Model switch (single GPU — one resident model at a time):"
	@echo "  make ninfer-list"
	@echo "  make ninfer-status"
	@echo "  make ninfer-switch MODEL=qwen4-35b-a3b-gsq-iq3xxs-uncensored"
	@echo "  make ninfer-switch MODEL=muse-glimmer-1.5-30b-iq3xxs"
	@echo "  make ninfer-switch MODEL=qwen4-35b-a3b-dealign-uncensored"
	@echo "  make ninfer-switch MODEL=muse-glimmer-1.5-30b-nvfp4-uncensored"

ninfer-status: ## Show resident (loaded) vs gateway-advertised models
	bash scripts/switch-model.sh --status

ninfer-list: ## List switchable model profiles
	bash scripts/switch-model.sh --list

ninfer-switch: ## Switch resident model (commit+Flux+wait+verify). Usage: make ninfer-switch MODEL=<id>
	@if [ -z "$(MODEL)" ]; then echo "ERROR: set MODEL=<model-id> (see: make ninfer-list)"; exit 1; fi
	bash scripts/switch-model.sh "$(MODEL)"

db-grants: ## Audit tenant-role DB grants (exit 1 if any missing)
	bash scripts/check-db-grants.sh

db-grants-fix: ## Audit + re-grant missing tenant-role grants (tables/sequences/defaults)
	bash scripts/check-db-grants.sh --fix
