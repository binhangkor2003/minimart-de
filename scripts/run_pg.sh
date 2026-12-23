#!/usr/bin/env bash
set -euo pipefail

set -a; source .env; set +a

if docker container inspect minimart-pg >/dev/null 2>&1; then
  echo "Container minimart-pg đã tồn tại -> start lại"
  docker start minimart-pg >/dev/null
else
  echo "Chưa có container minimart-pg -> tạo mới"
  docker run -d --name minimart-pg \
    --env-file .env \
    -p "${POSTGRES_PORT}:5432" \
    -v minimart_pgdata:/var/lib/postgresql/data \
    postgres:16 >/dev/null
fi

# -h localhost: đi đường TCP, để bỏ qua server tạm lúc khởi tạo (chỉ nghe socket)
until docker exec minimart-pg pg_isready -h localhost -U "$POSTGRES_USER" >/dev/null 2>&1; do
  echo "Đang chờ Postgres..."; sleep 1
done
echo "Postgres sẵn sàng tại localhost:${POSTGRES_PORT}"