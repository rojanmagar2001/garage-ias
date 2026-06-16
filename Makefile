SHELL := /bin/bash
.DEFAULT_GOAL := help

STACK_NAME := garage
COMPOSE_FILE := docker-compose.yml

.PHONY: help setup deploy rm down ps logs-garage logs-ui logs-caddy cli bucket-create key-create bucket-allow

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

setup: ## First-time bootstrap: generates secrets, deploys the stack, assigns layout (./setup.sh)
	./setup.sh

deploy: ## Deploy or redeploy the stack (e.g. after an image tag bump or config change)
	docker stack deploy -c $(COMPOSE_FILE) $(STACK_NAME)

rm: ## [CRITICAL] Remove the entire stack -- stops the S3 API, web endpoint, and dashboard
	@read -p "This stops ALL services in the '$(STACK_NAME)' stack. Continue? [y/N] " ans; \
	[[ "$$ans" =~ ^[Yy]$$ ]] || { echo "Aborted."; exit 1; }
	docker stack rm $(STACK_NAME)

down: rm ## Alias for 'rm'

ps: ## Show stack task status
	docker stack ps $(STACK_NAME)

logs-garage: ## Tail Garage logs
	docker service logs -f $(STACK_NAME)_garage

logs-ui: ## Tail Garage UI logs
	docker service logs -f $(STACK_NAME)_garage-ui

logs-caddy: ## Tail Caddy logs
	docker service logs -f $(STACK_NAME)_caddy

cli: ## Run a garage CLI command, e.g. make cli ARGS="bucket list"
	@test -n "$(ARGS)" || { echo "Usage: make cli ARGS=\"<garage subcommand>\""; exit 1; }
	docker exec $$(docker ps -qf name=$(STACK_NAME)_garage) /garage -c /etc/garage.toml $(ARGS)

bucket-create: ## Create a bucket, e.g. make bucket-create NAME=mybucket
	@test -n "$(NAME)" || { echo "Usage: make bucket-create NAME=<bucket>"; exit 1; }
	docker exec $$(docker ps -qf name=$(STACK_NAME)_garage) /garage -c /etc/garage.toml bucket create $(NAME)

key-create: ## Create an access key, e.g. make key-create NAME=mykey
	@test -n "$(NAME)" || { echo "Usage: make key-create NAME=<key>"; exit 1; }
	docker exec $$(docker ps -qf name=$(STACK_NAME)_garage) /garage -c /etc/garage.toml key create $(NAME)

bucket-allow: ## Grant read/write on a bucket to a key, e.g. make bucket-allow BUCKET=mybucket KEY=mykey
	@test -n "$(BUCKET)" && test -n "$(KEY)" || { echo "Usage: make bucket-allow BUCKET=<bucket> KEY=<key>"; exit 1; }
	docker exec $$(docker ps -qf name=$(STACK_NAME)_garage) /garage -c /etc/garage.toml bucket allow $(BUCKET) --key $(KEY) --read --write
