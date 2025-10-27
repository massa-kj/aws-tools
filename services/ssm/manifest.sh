#!/usr/bin/env bash
#=============================================================
# manifest.sh - SSM Service Manifest
#=============================================================

SERVICE_NAME="ssm"
SERVICE_DESC="Manage SSM Parameter Store resources"
SERVICE_VERSION="1.0.0"

# Service capabilities
SERVICE_COMMANDS=(
    "param"
)

# Service configuration
SERVICE_CONFIG_REQUIRED="false"
SERVICE_AUTH_REQUIRED="true"
