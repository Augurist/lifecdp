.PHONY: help build run stop clean logs shell sync test

help:
	@echo "Available commands:"
	@echo "  make build   - Build Docker containers"
	@echo "  make run     - Start the application"
	@echo "  make stop    - Stop the application"
	@echo "  make clean   - Remove containers and volumes"
	@echo "  make logs    - View application logs"
	@echo "  make shell   - Open shell in container"
	@echo "  make sync    - Sync health data from all oracles"
	@echo "  make test    - Run tests"

build:
	docker compose build

run:
	docker compose up -d
	@echo "✅ Life CDP running at http://localhost:6000"

stop:
	docker compose down

clean:
	docker compose down -v
	rm -f vault.db

logs:
	docker compose logs -f

shell:
	docker compose exec web /bin/bash

sync:
	curl -X POST http://localhost:6000/api/oracles/sync

test:
	docker compose exec web python -m pytest tests/

dev:
	python app.py
