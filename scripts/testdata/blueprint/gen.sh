#!/usr/bin/env bash
# Gera as duas fixtures do blueprint (app e lib) e o gabarito, sem commitar nada no repo.
#   gen.sh [saída]        cria <saída>/app, <saída>/lib e <saída>/gabarito.json e imprime o
#                         caminho absoluto resolvido de <saída>. Sem argumento usa mktemp.
#                         Saída que exista e não seja diretório vazio: USO, exit 2.
#   gen.sh --scaffold X   escreve só a fixture X (app|lib) no diretório corrente, que precisa
#                         estar vazio (senão USO, exit 2), sem gabarito e sem imprimir caminho
#                         (contrato do context.scaffold_script do eval).
# Argumento vazio ou flag desconhecida: USO, exit 2.
# Cada fixture é um repo git de um commit com identidade e datas fixas: duas gerações dão o
# mesmo HEAD. Uma função por fixture, usada pelos dois modos.
set -euo pipefail

die() { echo "gen.sh: $*" >&2; exit 2; }

# Isola do git do usuário: sem config global/sistema, sem ignore global (core.excludesFile cai
# no XDG mesmo sem config), sem hooks, sem assinatura, e sem o repo do chamador (dentro de um
# hook, GIT_DIR apontaria o commit da fixture para ele).
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
export GIT_AUTHOR_DATE="2026-01-01T00:00:00+0000" GIT_COMMITTER_DATE="2026-01-01T00:00:00+0000"

# commit_fixture <dir>: repo novo em main com um commit de tudo que já está em <dir>.
commit_fixture() {
  local d=$1
  git init -q -b main --template= "$d"
  git -C "$d" -c core.excludesFile=/dev/null add -A
  git -C "$d" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c core.autocrlf=false \
    commit -q -m "fixture"
}

# put <arquivo>: grava stdin em <arquivo>, criando o diretório pai.
put() { mkdir -p "$(dirname "$1")"; cat > "$1"; }

make_app() {
  local d=$1
  put "$d/package.json" <<'X'
{
  "name": "orders-monorepo",
  "private": true,
  "workspaces": ["packages/*"]
}
X
  put "$d/packages/shared/package.json" <<'X'
{
  "name": "@orders/shared",
  "version": "1.0.0",
  "main": "src/index.ts"
}
X
  put "$d/packages/shared/src/index.ts" <<'X'
// Nome da fila de pedidos: API publica, worker consome.
export const ORDERS_QUEUE = "orders-queue";

export type Order = { id: string; total: number };
X
  put "$d/packages/api/package.json" <<'X'
{
  "name": "@orders/api",
  "version": "1.0.0",
  "main": "src/server.ts",
  "dependencies": { "@orders/shared": "*", "express": "4.21.2", "ioredis": "5.4.1" }
}
X
  put "$d/packages/api/src/server.ts" <<'X'
import express from "express";
import Redis from "ioredis";
import { ORDERS_QUEUE, type Order } from "@orders/shared";

const app = express();
const redis = new Redis(process.env.REDIS_URL ?? "redis://redis:6379");
app.use(express.json());

app.post("/orders", async (req, res) => {
  const order: Order = req.body;
  await redis.lpush(ORDERS_QUEUE, JSON.stringify(order));
  res.status(202).json({ queued: order.id });
});

app.listen(3000);
X
  put "$d/worker/requirements.txt" <<'X'
redis==5.2.1
psycopg2-binary==2.9.10
X
  put "$d/worker/main.py" <<'X'
import json
import os

import psycopg2
import redis

ORDERS_QUEUE = "orders-queue"  # mesmo nome de packages/shared/src/index.ts

r = redis.Redis.from_url(os.environ.get("REDIS_URL", "redis://redis:6379"))
db = psycopg2.connect(os.environ.get("DATABASE_URL", "postgres://app:app@postgres:5432/orders"))

while True:
    _, raw = r.brpop(ORDERS_QUEUE)
    order = json.loads(raw)
    with db, db.cursor() as cur:
        cur.execute("INSERT INTO orders (id, total) VALUES (%s, %s)", (order["id"], order["total"]))
X
  put "$d/worker/Dockerfile" <<'X'
FROM python:3.13-slim
WORKDIR /worker
COPY . .
RUN pip install -r requirements.txt
CMD ["python", "main.py"]
X
  put "$d/docker-compose.yml" <<'X'
services:
  api:
    build: .
    ports: ["3000:3000"]
    depends_on: [redis]
  worker:
    build: ./worker
    depends_on: [redis, postgres]
  redis:
    image: redis:7
  postgres:
    image: postgres:16
    environment:
      POSTGRES_USER: app
      POSTGRES_PASSWORD: app
      POSTGRES_DB: orders
X
  put "$d/Dockerfile" <<'X'
FROM oven/bun:1
WORKDIR /app
COPY . .
RUN bun install
CMD ["bun", "packages/api/src/server.ts"]
X
  put "$d/.github/workflows/deploy.yml" <<'X'
name: deploy
on:
  push:
    branches: [main]
jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - run: docker build -t orders-api .
      - run: docker push orders-api
X
  put "$d/db/migrations/001_init.sql" <<'X'
-- Pedidos gravados pelo worker.
CREATE TABLE orders (
  id TEXT PRIMARY KEY,
  total NUMERIC NOT NULL
);

CREATE TABLE order_items (
  id SERIAL PRIMARY KEY,
  order_id TEXT NOT NULL REFERENCES orders (id),
  sku TEXT NOT NULL
);
X
  put "$d/env.example" <<'X'
REDIS_URL=redis://redis:6379
DATABASE_URL=postgres://app:app@postgres:5432/orders
X
  commit_fixture "$d"
}

make_lib() {
  local d=$1
  put "$d/package.json" <<'X'
{
  "name": "slugify-lite",
  "version": "1.0.0",
  "main": "src/index.ts",
  "scripts": { "test": "bun test" }
}
X
  put "$d/src/index.ts" <<'X'
export function slugify(input: string): string {
  return input
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
}
X
  put "$d/src/index.test.ts" <<'X'
import { expect, test } from "bun:test";
import { slugify } from "./index";

test("slugify", () => {
  expect(slugify("Hello, World!")).toBe("hello-world");
});
X
  commit_fixture "$d"
}

make_one() {
  case $1 in
    app) make_app "$2" ;;
    lib) make_lib "$2" ;;
    *) die "fixture desconhecida: $1 (app|lib)" ;;
  esac
}

if [ "${1:-}" = "--scaffold" ]; then
  [ $# -eq 2 ] || die "uso: gen.sh --scaffold app|lib"
  [ -z "$(ls -A)" ] || die "diretório corrente não está vazio: $PWD"
  make_one "$2" "$PWD"
  exit 0
fi

[ $# -le 1 ] || die "uso: gen.sh [saída] | gen.sh --scaffold app|lib"
if [ $# -eq 1 ]; then
  case $1 in ''|-*) die "uso: gen.sh [saída] | gen.sh --scaffold app|lib" ;; esac
  out=$1
  if [ -e "$out" ] && { [ ! -d "$out" ] || [ -n "$(ls -A "$out")" ]; }; then
    die "saída já existe e não está vazia: $out"
  fi
  mkdir -p "$out"
else
  out=$(mktemp -d "${TMPDIR:-/tmp}/blueprint-fixture.XXXXXX")
fi
out=$(cd "$out" && pwd -P)

make_one app "$out/app"
make_one lib "$out/lib"

cat > "$out/gabarito.json" <<'X'
{"app":{"pecas":[
{"id":"api","arquivo":"packages/api/src/server.ts"},
{"id":"shared","arquivo":"packages/shared/src/index.ts"},
{"id":"worker","arquivo":"worker/main.py"},
{"id":"fila","arquivo":"docker-compose.yml"},
{"id":"banco","arquivo":"docker-compose.yml"},
{"id":"build","arquivo":"Dockerfile"},
{"id":"deploy","arquivo":".github/workflows/deploy.yml"}],
"setas":[
{"de":"api","para":"fila","arquivo_de":"packages/api/src/server.ts","arquivo_para":"docker-compose.yml"},
{"de":"fila","para":"worker","arquivo_de":"docker-compose.yml","arquivo_para":"worker/main.py"},
{"de":"worker","para":"banco","arquivo_de":"worker/main.py","arquivo_para":"docker-compose.yml"}],
"montagem":{"pecas":[
{"id":"shared","arquivo":"packages/shared/package.json"},
{"id":"api","arquivo":"packages/api/package.json"},
{"id":"worker","arquivo":"docker-compose.yml"},
{"id":"dockerfile","arquivo":"Dockerfile"},
{"id":"deploy","arquivo":".github/workflows/deploy.yml"}],
"setas":[
{"de":"api","para":"shared","arquivo_de":"packages/api/src/server.ts","arquivo_para":"packages/shared/package.json"},
{"de":"dockerfile","para":"deploy","arquivo_de":"Dockerfile","arquivo_para":".github/workflows/deploy.yml"}]},
"er":{"pecas":[
{"id":"orders","arquivo":"db/migrations/001_init.sql"},
{"id":"order_items","arquivo":"db/migrations/001_init.sql"}],
"setas":[
{"de":"order_items","para":"orders","arquivo_de":"db/migrations/001_init.sql","arquivo_para":"db/migrations/001_init.sql"}]},
"fluxo":{"entrada":{"arquivo":"Dockerfile","linha":5},"tipo":"sequence","pecas":["api","redis","worker","postgres"],
"setas":[
{"de":"api","para":"fila","arquivo_de":"packages/api/src/server.ts","arquivo_para":"docker-compose.yml"},
{"de":"fila","para":"worker","arquivo_de":"docker-compose.yml","arquivo_para":"worker/main.py"},
{"de":"worker","para":"banco","arquivo_de":"worker/main.py","arquivo_para":"docker-compose.yml"}]}},
"lib":{"pecas":[
{"id":"pacote","arquivo":"package.json"},
{"id":"fonte","arquivo":"src/index.ts"},
{"id":"teste","arquivo":"src/index.test.ts"}],
"setas":[]}}
X
printf '%s\n' "$out"
