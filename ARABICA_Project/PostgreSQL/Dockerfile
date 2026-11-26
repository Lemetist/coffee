FROM postgres:18

WORKDIR /project/sql
COPY *.sql ./
COPY --chmod=755 docker-init.sh /docker-entrypoint-initdb.d/01_install.sh
