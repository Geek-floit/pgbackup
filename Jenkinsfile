pipeline {
    agent any

    options {
        timestamps()
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '10'))
    }

    parameters {
        choice(
            name: 'ACTION',
            choices: ['backup', 'restore-latest', 'restore-selected', 'verify-backup'],
            description: 'Операция для выполнения'
        )
        string(
            name: 'BACKUP_FILE',
            defaultValue: '',
            description: 'Путь к .dump для restore-selected (пусто = последний)'
        )
    }

    environment {
        PROJECT_DIR = '/opt/pgbackup'
        BACKUP_DIR  = '/var/backups/pgbackup'
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
            }
        }

        stage('Prepare workspace') {
            steps {
                sh '''
		    #!/usr/bin/env bash
                    set -euo pipefail
                    sudo mkdir -p "$PROJECT_DIR" "$BACKUP_DIR"
                    sudo cp docker-compose.yml "$PROJECT_DIR/docker-compose.yml"
                    sudo cp init.sql           "$PROJECT_DIR/init.sql"
                    sudo mkdir -p "$PROJECT_DIR/config" "$PROJECT_DIR/scripts"
                    sudo cp config/config.env  "$PROJECT_DIR/config/config.env"
                    sudo cp scripts/backup.sh  "$PROJECT_DIR/scripts/backup.sh"
                    sudo cp scripts/restore.sh "$PROJECT_DIR/scripts/restore.sh"
                    sudo chmod +x "$PROJECT_DIR/scripts/"*.sh
                '''
            }
        }

        stage('Ensure PostgreSQL is up') {
            steps {
                sh '''
		    #!/usr/bin/env bash
                    set -euo pipefail
                    cd "$PROJECT_DIR"
                    sudo docker compose up -d
                    for i in $(seq 1 30); do
                        if sudo docker exec pgbackup-db pg_isready -U appuser -d appdb >/dev/null 2>&1; then
                            exit 0
                        fi
                        sleep 2
                    done
                    echo "PostgreSQL did not become ready"
                    exit 1
                '''
            }
        }

        stage('Execute action') {
            steps {
                script {
                    if (params.ACTION == 'backup') {
                        sh '''
			    #!/usr/bin/env bash
                            set -euo pipefail
                            sudo "$PROJECT_DIR/scripts/backup.sh"
                            ls -lh "$BACKUP_DIR"
                        '''
                    } else if (params.ACTION == 'restore-latest') {
                        sh '''
			    #!/usr/bin/env bash
                            set -euo pipefail
                            DUMP="$(ls -1t "$BACKUP_DIR"/appdb_*.dump | head -n1)"
                            echo "Restoring: $DUMP"
                            sudo "$PROJECT_DIR/scripts/restore.sh" "$DUMP"
                            sudo docker exec pgbackup-db psql -U appuser -d appdb \
                              -c "SELECT * FROM app_data ORDER BY id;"
                        '''
                    } else if (params.ACTION == 'restore-selected') {
                        sh '''
			    #!/usr/bin/env bash
                            set -euo pipefail
                            DUMP="${BACKUP_FILE:-$(ls -1t "$BACKUP_DIR"/appdb_*.dump | head -n1)}"
                            echo "Restoring: $DUMP"
                            sudo "$PROJECT_DIR/scripts/restore.sh" "$DUMP"
                            sudo docker exec pgbackup-db psql -U appuser -d appdb \
                              -c "SELECT * FROM app_data ORDER BY id;"
                        '''
                    } else if (params.ACTION == 'verify-backup') {
                        sh '''
			    #!/usr/bin/env bash
                            set -euo pipefail
                            DUMP="$(ls -1t "$BACKUP_DIR"/appdb_*.dump | head -n1)"
                            echo "Verifying archive: $DUMP"
                            (cd "$BACKUP_DIR" && sha256sum -c "$(basename "$DUMP").sha256")
                            sudo docker exec -i pgbackup-db pg_restore --list < "$DUMP" >/dev/null
                            cat "${DUMP%.dump}.meta"
                            echo "Archive verified OK"
                        '''
                    } else {
                        error "Unknown ACTION: ${params.ACTION}"
                    }
                }
            }
        }

        stage('Show recent backups') {
            steps {
                sh '''
		    #!/usr/bin/env bash
                    echo "=== Backups in $BACKUP_DIR ==="
                    ls -1t "$BACKUP_DIR"/appdb_*.dump 2>/dev/null | head -n 10 || true
                    echo "=== Latest meta ==="
                    LATEST="$(ls -1t "$BACKUP_DIR"/appdb_*.meta 2>/dev/null | head -n1 || true)"
                    [ -n "$LATEST" ] && cat "$LATEST" || echo "no meta yet"
                '''
            }
        }
    }

    post {
        success {
            echo "Pipeline finished successfully: ACTION=${params.ACTION}"
        }
        failure {
            echo "Pipeline failed: ACTION=${params.ACTION}"
        }
    }
}
