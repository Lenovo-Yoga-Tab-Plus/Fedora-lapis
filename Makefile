# Fedora lapis image builder
#
# Usage:
#   make builder          Build the Docker builder image
#   make image            Build the GNOME, Plasma, and Cutefish disk images
#   make gnome            Build the GNOME disk image
#   make plasma           Build the Plasma disk image
#   make cutefish         Build the Cutefish disk image
#   make clean            Remove generated images

SHELL := /bin/bash
BUILDER_IMAGE := fedora-lapis-builder
OUTPUT_DIR := output

BUILD_GIT_REV ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
LAPIS_REPO_URL ?=

DOCKER_RUN := docker run --rm --privileged \
	-v "$(CURDIR)/$(OUTPUT_DIR):/build/output" \
	-v /dev:/dev \
	-e BUILD_GIT_REV="$(BUILD_GIT_REV)" \
	-e LAPIS_REPO_URL="$(LAPIS_REPO_URL)" \
	$(BUILDER_IMAGE)

.PHONY: help builder image gnome plasma cutefish clean check-docker

help:
	@echo "Fedora lapis image builder"
	@echo
	@echo "Targets:"
	@echo "  builder   Build the Docker builder image"
	@echo "  image     Build the GNOME, Plasma, and Cutefish disk images"
	@echo "  gnome     Build the GNOME disk image"
	@echo "  plasma    Build the Plasma disk image"
	@echo "  cutefish  Build the Cutefish disk image"
	@echo "  clean     Remove generated images"
	@echo
	@echo "Environment variables:"
	@echo "  LAPIS_REPO_URL     DNF repo baseurl (default: lapis-pkgs Pages)"
	@echo "  BUILD_GIT_REV      Git revision stamped into build metadata"

check-docker:
	@command -v docker >/dev/null || { echo "docker is required but not installed."; exit 1; }

builder: check-docker
	docker build -t $(BUILDER_IMAGE) .

$(OUTPUT_DIR):
	mkdir -p $(OUTPUT_DIR)

image: builder $(OUTPUT_DIR)
	$(DOCKER_RUN)

gnome: builder $(OUTPUT_DIR)
	docker run --rm --privileged \
		-v "$(CURDIR)/$(OUTPUT_DIR):/build/output" \
		-v /dev:/dev \
		-e BUILD_GIT_REV="$(BUILD_GIT_REV)" \
		-e LAPIS_REPO_URL="$(LAPIS_REPO_URL)" \
		-e BUILD_VARIANTS=gnome \
		$(BUILDER_IMAGE)

plasma: builder $(OUTPUT_DIR)
	docker run --rm --privileged \
		-v "$(CURDIR)/$(OUTPUT_DIR):/build/output" \
		-v /dev:/dev \
		-e BUILD_GIT_REV="$(BUILD_GIT_REV)" \
		-e LAPIS_REPO_URL="$(LAPIS_REPO_URL)" \
		-e BUILD_VARIANTS=plasma \
		$(BUILDER_IMAGE)

cutefish: builder $(OUTPUT_DIR)
	docker run --rm --privileged \
		-v "$(CURDIR)/$(OUTPUT_DIR):/build/output" \
		-v /dev:/dev \
		-e BUILD_GIT_REV="$(BUILD_GIT_REV)" \
		-e LAPIS_REPO_URL="$(LAPIS_REPO_URL)" \
		-e BUILD_VARIANTS=cutefish \
		$(BUILDER_IMAGE)

clean:
	rm -rf $(OUTPUT_DIR)/*
