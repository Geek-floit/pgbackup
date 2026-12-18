# Вариант 6. Резервное копирование и восстановление PostgreSQL

## Что автоматизировано

- PostgreSQL 16 в Docker.
- Ежедневный `pg_dump -Fc` через systemd timer.
- Проверка архива через `pg_restore --list`.
- SHA-256 и метаданные с `row_count` / `data_hash`.
- Retention: минимум 3 копии, остальные старше 7 дней удаляются.
- Восстановление выбранной копии с предварительной проверкой во временной БД.
- Jenkins pipeline, который берёт `Jenkinsfile` из GitHub (Multibranch / Pipeline from SCM), а не из UI.

## Требования

- Ubuntu 22.04/24.04.
- Docker Engine + Compose v2.
- Ansible.
- Jenkins (уже установлен).
- Git.

## Развёртывание через Ansible

```bash
ansible-playbook -i ansible/inventory.ini ansible/site.yml
```

## Развёртывание без Ansible

```bash
sudo mkdir -p /opt/pgbackup /var/backups/pgbackup
sudo cp -r . /opt/pgbackup/
sudo chmod +x /opt/pgbackup/scripts/*.sh
sudo cp /opt/pgbackup/systemd/pgbackup.service /etc/systemd/system/
sudo cp /opt/pgbackup/systemd/pgbackup.timer   /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now pgbackup.timer
cd /opt/pgbackup && sudo docker compose up -d
```

## Jenkins

1. Push репозитория в GitHub: `https://github.com/Geek-floit/pgbackup`.
2. Jenkins → New Item → **Multibranch Pipeline** (или **Pipeline** → Definition: **Pipeline script from SCM**).
3. SCM: Git, Repository URL: `https://github.com/Geek-floit/pgbackup.git`.
4. Branch Specifier: `*/main`. Script Path: `Jenkinsfile`.
5. Jenkins читает `Jenkinsfile` из репозитория, в UI ничего не пишется.
6. Build with Parameters → ACTION = `backup` / `restore-latest` / `restore-selected` / `verify-backup`.

## Ручной backup

```bash
sudo systemctl start pgbackup.service
sudo journalctl -u pgbackup.service -n 30 --no-pager
ls -lh /var/backups/pgbackup
```

## Восстановление

```bash
DUMP=$(ls -1t /var/backups/pgbackup/appdb_*.dump | head -n1)
sudo /opt/pgbackup/scripts/restore.sh "$DUMP"
```

## Негативные сценарии

### Повреждённый архив

```bash
DUMP=$(ls -1t /var/backups/pgbackup/appdb_*.dump | head -n1)
head -c 64 "$DUMP" > /tmp/corrupt.dump
sha256sum /tmp/corrupt.dump | sed 's#/tmp/##' > /tmp/corrupt.dump.sha256
cp "${DUMP%.dump}.meta" /tmp/corrupt.meta
sudo /opt/pgbackup/scripts/restore.sh /tmp/corrupt.dump
```

Ожидается `pg_restore --list failed`, целевая БД не меняется.

### Несовпадение метаданных

```bash
DUMP=$(ls -1t /var/backups/pgbackup/appdb_*.dump | head -n1)
cp "$DUMP" /tmp/badmeta.dump
sha256sum /tmp/badmeta.dump | sed 's#/tmp/##' > /tmp/badmeta.dump.sha256
cp "${DUMP%.dump}.meta" /tmp/badmeta.meta
sed -i 's/^row_count=.*/row_count=999/' /tmp/badmeta.meta
sudo /opt/pgbackup/scripts/restore.sh /tmp/badmeta.dump
```

Ожидается `row count mismatch`, целевая БД не меняется.

### Недоступна БД

```bash
sudo docker stop pgbackup-db
sudo systemctl start pgbackup.service
sudo journalctl -u pgbackup.service -n 30 --no-pager
sudo docker start pgbackup-db
sleep 3
sudo systemctl start pgbackup.service
```

Первый запуск: ошибка `container pgbackup-db is not running`. Второй — успешно.

## Повторное выполнение

```bash
sudo systemctl start pgbackup.service
sleep 1
sudo systemctl start pgbackup.service
ls -1t /var/backups/pgbackup/appdb_*.dump
```

Каждый запуск создаёт новый `.dump`, `.sha256`, `.meta`. Retention оставляет последние 3 копии и удаляет старые старше 7 дней.
