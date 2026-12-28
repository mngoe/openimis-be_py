#!/bin/bash
# entrypoint.sh — openIMIS backend (version corrigée)
# CORRIGÉ : aucune installation (pip) au démarrage. Le code exécuté est celui de l'image, figé au build.
set -e

cd /openimis-be/openIMIS/
export DJANGO_SETTINGS_MODULE="${DJANGO_SETTINGS_MODULE:-openIMIS.settings}"

echo "=== Modules embarqués dans l'image (build) ==="
cat /openimis-be/MODULES.lock 2>/dev/null || echo "MODULES.lock absent : image non conforme"

show_help() {
  echo """
  Commands
  ---------------------------------------------------------------
  start            : start django
  worker           : start Celery worker
  start_asgi       : daphne
  start_wsgi       : gunicorn
  manage           : run django manage.py
  bash             : run bash
  """
}

init() {
  if [ "${DJANGO_MIGRATE,,}" == "true" ] || [ -z "$SCHEDULER_AUTOSTART" ]; then
    echo "Migrating..."
    python manage.py migrate
    export SCHEDULER_AUTOSTART=False
  fi
}

case "$1" in
  "start" )
    init
    echo "Starting Django..."
    python server.py
  ;;
  "start_asgi" )
    init
    echo "Starting Django ASGI..."
    daphne -b "${ASGI_IP:-0.0.0.0}" -p "${ASGI_PORT:-8000}" "${ASGI_APPLICATION:-openIMIS.asgi:application}"
  ;;
  "start_wsgi" )
    init
    echo "Starting Django WSGI..."
    # CORRIGÉ : logs gunicorn sur stdout/stderr → visibles dans docker logs et conservés (preuves)
    exec gunicorn -b "${WSGI_IP:-0.0.0.0}:${WSGI_PORT:-8000}" -w "${WSGI_WORKERS:-4}" \
      --timeout "${WSGI_TIMEOUT:-600}" --error-logfile - --access-logfile - \
      "${WSGI_APPLICATION:-openIMIS.wsgi}"
  ;;
  "worker" )
    echo "Starting Celery (base ${DB_NAME})..."
    exec celery -A openIMIS worker --loglevel="${CELERY_LOG_LEVEL:-INFO}" --concurrency=4
  ;;
  "manage" )
    exec ./manage.py "${@:2}"
  ;;
  "bash" )
    exec bash
  ;;
  * )
    show_help
  ;;
esac

