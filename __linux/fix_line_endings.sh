#!/bin/bash
# Fix line endings for shell scripts in WSL
# Usage: ./fix_line_endings.sh [file_pattern]

PATTERN="${1:-*.sh}"

echo "Fixing line endings for $PATTERN files..."

# Convert CRLF to LF for all matching files
find . -name "$PATTERN" -type f -exec dos2unix {} \; 2>/dev/null || {
    # If dos2unix is not available, use sed
    find . -name "$PATTERN" -type f -exec sed -i 's/\r$//' {} \;
}

echo "Line endings fixed for $PATTERN files"