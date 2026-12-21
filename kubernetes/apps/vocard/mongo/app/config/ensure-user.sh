#!/bin/sh
# Ensure the MongoDB application user exists and can authenticate under --auth.
#
# On an existing PVC where the user already exists, verify authenticated login
# first (unauthenticated user management is refused once --auth is enabled).
# On a fresh/wiped PVC with zero users, MongoDB's localhost exception allows
# creating the initial user from localhost, then verifies authenticated login.
#
# Values come from container env vars, never command lines, so no secret is echoed.
set -eu

echo "ensure-user: waiting for mongod to accept connections"
ready=0
i=0
while [ "$i" -lt 60 ]; do
  if mongosh --quiet --eval 'db.runCommand({ ping: 1 }).ok' >/dev/null 2>&1; then
    ready=1
    break
  fi
  i=$((i + 1))
  sleep 2
done

if [ "$ready" -ne 1 ]; then
  echo "ensure-user: mongod not reachable after 120s" >&2
  exit 1
fi

# Fast path: existing PVC where user & password already match under --auth.
if mongosh "$MONGODB_DB" -u "$MONGODB_USERNAME" -p "$MONGODB_PASSWORD" \
    --quiet --eval 'db.runCommand({ ping: 1 }).ok' >/dev/null 2>&1; then
  echo "ensure-user: auth OK for ${MONGODB_USERNAME}@${MONGODB_DB}"
  exit 0
fi

# Bootstrap path: fresh/wiped PVC with zero users (localhost exception).
echo "ensure-user: attempting first-user bootstrap via localhost exception"
mongosh "$MONGODB_DB" --quiet --eval '
  const user = process.env.MONGODB_USERNAME;
  const pwd = process.env.MONGODB_PASSWORD;
  const dbName = process.env.MONGODB_DB;
  const roles = [{ role: "root", db: "admin" }];
  if (db.getUser(user) !== null) {
    db.updateUser(user, { pwd: pwd, roles: roles });
    print("ensure-user: updated " + user + "@" + dbName);
  } else {
    db.createUser({ user: user, pwd: pwd, roles: roles });
    print("ensure-user: created " + user + "@" + dbName);
  }
'

echo "ensure-user: verifying authenticated login"
mongosh "$MONGODB_DB" -u "$MONGODB_USERNAME" -p "$MONGODB_PASSWORD" \
  --quiet --eval 'print("ensure-user: auth OK")'
