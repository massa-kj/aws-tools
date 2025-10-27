#!/usr/bin/env bash
#=============================================================
# ui.sh - SSM Parameter Store UI Layer
#=============================================================

set -euo pipefail

# Load dependencies
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "${BASE_DIR}/common/logger.sh"
source "${BASE_DIR}/common/utils.sh"
source "${BASE_DIR}/services/ssm/lib.sh"
source "${BASE_DIR}/services/ssm/api.sh"

#=============================================================
# Help Text
#=============================================================

show_ssm_help() {
    cat << 'EOF'
AWS Tools - SSM Parameter Store

USAGE:
    awstools.sh ssm param <command> [options]

COMMANDS:
    list        List parameters
    get         Get a single parameter
    set         Set/update a parameter
    delete      Delete a parameter
    export      Export parameters to different formats
    import      Import parameters from file
    help        Show this help

EXAMPLES:
    # List all parameters
    awstools.sh ssm param list

    # List parameters under a specific path
    awstools.sh ssm param list --path /myapp/

    # List parameters recursively with values
    awstools.sh ssm param list --path /myapp/ --recursive --with-values

    # Get a parameter value
    awstools.sh ssm param get /myapp/database/password

    # Get a SecureString parameter (decrypted)
    awstools.sh ssm param get /myapp/database/password --decrypt

    # Set a string parameter
    awstools.sh ssm param set /myapp/database/host "db.example.com"

    # Set a secure parameter
    awstools.sh ssm param set /myapp/api/key "secret123" --type SecureString

    # Update an existing parameter
    awstools.sh ssm param set /myapp/config/debug "true" --overwrite

    # Delete a parameter
    awstools.sh ssm param delete /myapp/old/setting

    # Export parameters as environment variables
    awstools.sh ssm param export /myapp/ --output env

    # Export parameters as JSON
    awstools.sh ssm param export /myapp/ --output json --decrypt

    # Import parameters from .env file
    awstools.sh ssm param import config.env --path-prefix /myapp/

GLOBAL OPTIONS:
    --profile PROFILE    AWS profile to use
    --region REGION      AWS region to use
    --dry-run           Show what would be done without executing
    --help              Show help information

For more information about a specific command, use:
    awstools.sh ssm param <command> --help
EOF
}

show_param_list_help() {
    cat << 'EOF'
List SSM Parameters

USAGE:
    awstools.sh ssm param list [options]

OPTIONS:
    --path PATH           List parameters under specific path
    --recursive           Include parameters in subdirectories
    --with-values         Include parameter values in output
    --filter NAME         Filter parameters by name pattern
    --format FORMAT       Output format: table, json (default: table)
    --max-results N       Maximum number of results (default: 50)

EXAMPLES:
    # List all parameters
    awstools.sh ssm param list

    # List parameters under /myapp/
    awstools.sh ssm param list --path /myapp/

    # List all parameters recursively with values
    awstools.sh ssm param list --path /myapp/ --recursive --with-values

    # Filter parameters by name
    awstools.sh ssm param list --filter "*password*"

    # Get JSON output
    awstools.sh ssm param list --format json
EOF
}

show_param_get_help() {
    cat << 'EOF'
Get SSM Parameter

USAGE:
    awstools.sh ssm param get <name> [options]

ARGUMENTS:
    name                  Parameter name (must start with /)

OPTIONS:
    --decrypt             Decrypt SecureString parameters
    --format FORMAT       Output format: key-value, json, value-only (default: key-value)

EXAMPLES:
    # Get parameter information
    awstools.sh ssm param get /myapp/database/host

    # Get decrypted SecureString value
    awstools.sh ssm param get /myapp/database/password --decrypt

    # Get only the value
    awstools.sh ssm param get /myapp/config/debug --format value-only

    # Get JSON output
    awstools.sh ssm param get /myapp/database/host --format json
EOF
}

show_param_set_help() {
    cat << 'EOF'
Set SSM Parameter

USAGE:
    awstools.sh ssm param set <name> <value> [options]

ARGUMENTS:
    name                  Parameter name (must start with /)
    value                 Parameter value

OPTIONS:
    --type TYPE           Parameter type: String, SecureString, StringList
    --overwrite           Overwrite existing parameter without confirmation
    --description DESC    Parameter description

EXAMPLES:
    # Set a string parameter
    awstools.sh ssm param set /myapp/database/host "db.example.com"

    # Set a secure parameter
    awstools.sh ssm param set /myapp/api/key "secret123" --type SecureString

    # Update existing parameter
    awstools.sh ssm param set /myapp/config/debug "true" --overwrite

    # Set with description
    awstools.sh ssm param set /myapp/version "1.0.0" --description "Application version"

Note: If type is not specified, it will be auto-detected based on the value.
EOF
}

show_param_delete_help() {
    cat << 'EOF'
Delete SSM Parameter

USAGE:
    awstools.sh ssm param delete <name> [options]

ARGUMENTS:
    name                  Parameter name (must start with /)

OPTIONS:
    --force              Delete without confirmation

EXAMPLES:
    # Delete a parameter (with confirmation)
    awstools.sh ssm param delete /myapp/old/setting

    # Force delete without confirmation
    awstools.sh ssm param delete /myapp/temp/value --force
EOF
}

show_param_export_help() {
    cat << 'EOF'
Export SSM Parameters

USAGE:
    awstools.sh ssm param export <path> [options]

ARGUMENTS:
    path                  Parameter path to export

OPTIONS:
    --recursive          Include parameters in subdirectories (default: true)
    --decrypt            Decrypt SecureString parameters
    --output FORMAT      Output format: env, json, yaml (default: env)

EXAMPLES:
    # Export as environment variables
    awstools.sh ssm param export /myapp/ --output env

    # Export as JSON with decryption
    awstools.sh ssm param export /myapp/ --output json --decrypt

    # Export specific path only (not recursive)
    awstools.sh ssm param export /myapp/database/ --recursive=false

    # Export as YAML
    awstools.sh ssm param export /myapp/ --output yaml
EOF
}

show_param_import_help() {
    cat << 'EOF'
Import SSM Parameters

USAGE:
    awstools.sh ssm param import <file> [options]

ARGUMENTS:
    file                  File to import parameters from

OPTIONS:
    --path-prefix PATH   Prefix to add to parameter names
    --format FORMAT      Input format: env, json (default: env)
    --overwrite         Overwrite existing parameters

EXAMPLES:
    # Import from .env file
    awstools.sh ssm param import config.env --path-prefix /myapp/

    # Import from JSON file
    awstools.sh ssm param import config.json --format json

    # Import with overwrite
    awstools.sh ssm param import config.env --overwrite
EOF
}

#=============================================================
# Command Parsing Functions
#=============================================================

parse_param_list_args() {
    local path=""
    local recursive="false"
    local with_values="false"
    local name_filter=""
    local format="table"
    local max_results="50"

    while [[ $# -gt 0 ]]; do
        case $1 in
            --path)
                path="$2"
                shift 2
                ;;
            --recursive)
                recursive="true"
                shift
                ;;
            --with-values)
                with_values="true"
                shift
                ;;
            --filter)
                name_filter="$2"
                shift 2
                ;;
            --format)
                format="$2"
                shift 2
                ;;
            --max-results)
                max_results="$2"
                shift 2
                ;;
            --help)
                show_param_list_help
                return 0
                ;;
            *)
                log_error "Unknown option: $1"
                show_param_list_help
                return 1
                ;;
        esac
    done

    # Execute list command
    local result
    if result=$(ssm_param_list "$path" "$recursive" "$with_values" "$name_filter" "$max_results"); then
        format_parameter_list "$result" "$with_values" "$format"
    else
        return 1
    fi
}

parse_param_get_args() {
    local name=""
    local decrypt="false"
    local format="key-value"

    # First argument should be the parameter name
    if [[ $# -gt 0 && ! "$1" =~ ^-- ]]; then
        name="$1"
        shift
    fi

    while [[ $# -gt 0 ]]; do
        case $1 in
            --decrypt)
                decrypt="true"
                shift
                ;;
            --format)
                format="$2"
                shift 2
                ;;
            --help)
                show_param_get_help
                return 0
                ;;
            *)
                log_error "Unknown option: $1"
                show_param_get_help
                return 1
                ;;
        esac
    done

    if [[ -z "$name" ]]; then
        log_error "Parameter name is required"
        show_param_get_help
        return 1
    fi

    # Execute get command
    local result
    if result=$(ssm_param_get "$name" "$decrypt"); then
        format_single_parameter "$result" "$format"
    else
        return 1
    fi
}

parse_param_set_args() {
    local name=""
    local value=""
    local type=""
    local overwrite="false"
    local description=""

    # First two arguments should be name and value
    if [[ $# -gt 0 && ! "$1" =~ ^-- ]]; then
        name="$1"
        shift
    fi

    if [[ $# -gt 0 && ! "$1" =~ ^-- ]]; then
        value="$1"
        shift
    fi

    while [[ $# -gt 0 ]]; do
        case $1 in
            --type)
                type="$2"
                shift 2
                ;;
            --overwrite)
                overwrite="true"
                shift
                ;;
            --description)
                description="$2"
                shift 2
                ;;
            --help)
                show_param_set_help
                return 0
                ;;
            *)
                log_error "Unknown option: $1"
                show_param_set_help
                return 1
                ;;
        esac
    done

    if [[ -z "$name" ]]; then
        log_error "Parameter name is required"
        show_param_set_help
        return 1
    fi

    if [[ -z "$value" ]]; then
        log_error "Parameter value is required"
        show_param_set_help
        return 1
    fi

    # Execute set command
    ssm_param_set "$name" "$value" "$type" "$overwrite" "$description"
}

parse_param_delete_args() {
    local name=""
    local force="false"

    # First argument should be the parameter name
    if [[ $# -gt 0 && ! "$1" =~ ^-- ]]; then
        name="$1"
        shift
    fi

    while [[ $# -gt 0 ]]; do
        case $1 in
            --force)
                force="true"
                shift
                ;;
            --help)
                show_param_delete_help
                return 0
                ;;
            *)
                log_error "Unknown option: $1"
                show_param_delete_help
                return 1
                ;;
        esac
    done

    if [[ -z "$name" ]]; then
        log_error "Parameter name is required"
        show_param_delete_help
        return 1
    fi

    # Execute delete command
    ssm_param_delete "$name" "$force"
}

parse_param_export_args() {
    local path=""
    local recursive="true"
    local decrypt="false"
    local output_format="env"

    # First argument should be the path
    if [[ $# -gt 0 && ! "$1" =~ ^-- ]]; then
        path="$1"
        shift
    fi

    while [[ $# -gt 0 ]]; do
        case $1 in
            --recursive)
                recursive="true"
                shift
                ;;
            --recursive=false)
                recursive="false"
                shift
                ;;
            --decrypt)
                decrypt="true"
                shift
                ;;
            --output)
                output_format="$2"
                shift 2
                ;;
            --help)
                show_param_export_help
                return 0
                ;;
            *)
                log_error "Unknown option: $1"
                show_param_export_help
                return 1
                ;;
        esac
    done

    if [[ -z "$path" ]]; then
        log_error "Parameter path is required"
        show_param_export_help
        return 1
    fi

    # Execute export command
    ssm_param_export "$path" "$recursive" "$decrypt" "$output_format"
}

parse_param_import_args() {
    local file=""
    local path_prefix=""
    local input_format="env"
    local overwrite="false"

    # First argument should be the file
    if [[ $# -gt 0 && ! "$1" =~ ^-- ]]; then
        file="$1"
        shift
    fi

    while [[ $# -gt 0 ]]; do
        case $1 in
            --path-prefix)
                path_prefix="$2"
                shift 2
                ;;
            --format)
                input_format="$2"
                shift 2
                ;;
            --overwrite)
                overwrite="true"
                shift
                ;;
            --help)
                show_param_import_help
                return 0
                ;;
            *)
                log_error "Unknown option: $1"
                show_param_import_help
                return 1
                ;;
        esac
    done

    if [[ -z "$file" ]]; then
        log_error "Input file is required"
        show_param_import_help
        return 1
    fi

    # Execute import command
    ssm_param_import "$file" "$path_prefix" "$input_format" "$overwrite"
}

#=============================================================
# Main Command Router
#=============================================================

# Main entry point for SSM service
main() {
    if [[ $# -eq 0 ]]; then
        show_ssm_help
        return 0
    fi

    local command="$1"
    shift

    case "$command" in
        "param")
            if [[ $# -eq 0 ]]; then
                log_error "Parameter subcommand is required"
                show_ssm_help
                return 1
            fi

            local subcommand="$1"
            shift

            case "$subcommand" in
                "list")
                    parse_param_list_args "$@"
                    ;;
                "get")
                    parse_param_get_args "$@"
                    ;;
                "set")
                    parse_param_set_args "$@"
                    ;;
                "delete")
                    parse_param_delete_args "$@"
                    ;;
                "export")
                    parse_param_export_args "$@"
                    ;;
                "import")
                    parse_param_import_args "$@"
                    ;;
                "help"|"--help")
                    show_ssm_help
                    ;;
                *)
                    log_error "Unknown parameter subcommand: $subcommand"
                    show_ssm_help
                    return 1
                    ;;
            esac
            ;;
        "help"|"--help")
            show_ssm_help
            ;;
        *)
            log_error "Unknown SSM command: $command"
            show_ssm_help
            return 1
            ;;
    esac
}

# Execute main function if script is called directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
