#!/bin/sh
# Ensure the MongoDB application user exists and can authenticate under --auth.
#
# 1. Fast path (existing PVC): verify authenticated login to $MONGODB_DB.
# 2. Bootstrap path (fresh/empty PVC under --auth): MongoDB's localhost
#    exception permits ONLY creating the first user in the `admin` database
#    (never `usersInfo`/`getUser`). Create the admin root user, authenticate as
#    it, and then create/update the application user in $MONGODB_DB so the
#    vocard URI (`mongodb://vocard:...@mongo.vocard.svc:27017/vocard`) works.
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

# Fast path: existing PVC where app user & password already match under --auth.
if mongosh "$MONGODB_DB" -u "$MONGODB_USERNAME" -p "$MONGODB_PASSWORD" \
    --quiet --eval 'db.runCommand({ ping: 1 }).ok' >/dev/null 2>&1; then
  echo "ensure-user: auth OK for ${MONGODB_USERNAME}@${MONGODB_DB}"
  exit 0
fi

# Bootstrap step 1: create admin root user via localhost exception if missing.
if ! mongosh admin -u "$MONGODB_USERNAME" -p "$MONGODB_PASSWORD" \
    --quiet --eval 'db.runCommand({ ping: 1 }).ok' >/dev/null 2>&1; then
  echo "ensure-user: bootstrapping admin root user via localhost exception"
  mongosh admin --quiet --eval '
    db.createUser({
      user: process.env.MONGODB_USERNAME,
      pwd: process.env.MONGODB_PASSWORD,
      roles: [{ role: "root", db: "admin" }],
    });
  '
fi

# Bootstrap step 2: authenticate as admin root and ensure app-db user exists.
echo "ensure-user: ensuring ${MONGODB_USERNAME}@${MONGODB_DB}"
mongosh admin -u "$MONGODB_USERNAME" -p "$MONGODB_PASSWORD" --quiet --eval '
  const appDb = db.getSiblingDB(process.env.MONGODB_DB);
  const user = process.env.MONGODB_USERNAME;
  const pwd = process.env.MONGODB_PASSWORD;
  const roles = [{ role: "root", db: "admin" }];
  if (appDb.getUser(user) !== null) {
    appDb.updateUser(user, { pwd: pwd, roles: roles });
    print("ensure-user: updated " + user + "@" + process.env.MONGODB_DB);
  } else {
    appDb.createUser({ user: user, pwd: pwd, roles: roles });
    print("ensure-user: created " + user + "@" + process.env.MONGODB_DB);
  }
'

echo "ensure-user: verifying authenticated login"
mongosh "$MONGODB_DB" -u "$MONGODB_USERNAME" -p "$MONGODB_PASSWORD" \
  --quiet --eval 'print("ensure-user: auth OK")'
