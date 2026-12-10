#!/usr/bin/env bash
# Makes RSA key pairs for your admin login and the four service users, in ~/.snowflake/keys
# (or $SNOWFLAKE_KEY_DIR). Keeps any key that already exists, so it's safe to rerun.
#
# The private keys are unencrypted and readable only by you. They never leave this machine
# and are never committed. In production they would live in a secrets manager.
set -euo pipefail

key_dir="${SNOWFLAKE_KEY_DIR:-$HOME/.snowflake/keys}"
mkdir -p "$key_dir"
chmod 700 "$key_dir"

for name in admin svc_ingest svc_transform svc_search svc_drafting; do
  private_key="$key_dir/$name.p8"
  public_key="$key_dir/$name.pub"
  if [[ -f "$private_key" ]]; then
    echo "Keeping $private_key"
  else
    openssl genrsa 2048 2>/dev/null | openssl pkcs8 -topk8 -inform PEM -nocrypt -out "$private_key"
    chmod 600 "$private_key"
    echo "Made $private_key"
  fi
  openssl rsa -in "$private_key" -pubout -out "$public_key" 2>/dev/null
done

admin_key=$(grep -v -- '-----' "$key_dir/admin.pub" | tr -d '\n')
cat <<EOF

Next, register your admin key. Paste all four lines into a Snowsight worksheet, signed in as
the user who created the account, and run them all. They find your user by itself, so you
don't need to type its name.

USE ROLE ACCOUNTADMIN;
SET admin_user = '"' || CURRENT_USER() || '"';
ALTER USER IDENTIFIER(\$admin_user) SET RSA_PUBLIC_KEY = '$admin_key';
DESCRIBE USER IDENTIFIER(\$admin_user);

In the DESCRIBE output, RSA_PUBLIC_KEY_FP should now have a value. The NAME and LOGIN_NAME
rows show what goes in connections.toml: use LOGIN_NAME as user.

snowflake/run_step1.sh registers the service users' keys itself.
EOF
