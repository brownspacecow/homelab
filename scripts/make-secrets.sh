#!/usr/bin/env bash
# Creates an age key (once) and the encrypted dufs secret.
# Needs: age, sops, openssl
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f age.agekey ] || age-keygen -o age.agekey
pub=$(age-keygen -y age.agekey)

cat > .sops.yaml <<YAML
creation_rules:
  - path_regex: .*\.sops\.yaml$
    encrypted_regex: ^(data|stringData)$
    age: $pub
YAML

hash=$(openssl passwd -6) # prompts for the dufs "admin" password
token=$(openssl rand -hex 32)
out=apps/dufs/secret.sops.yaml

cat > "$out" <<YAML
apiVersion: v1
kind: Secret
metadata:
  name: dufs
  namespace: dufs
stringData:
  DUFS_AUTH: 'admin:${hash}@/:rw|@/public:ro'
  DUFS_TOKENGEN_SECRET: '${token}'
YAML

sops --encrypt --in-place "$out" || { rm -f "$out"; exit 1; }
echo "Wrote $out. Back up age.agekey somewhere safe; it is not committed."
