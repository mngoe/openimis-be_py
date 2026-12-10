FROM --platform=linux/amd64 python:3.11-bookworm AS builder
ENV PYTHONUNBUFFERED=1
# CORRIGÉ : PostgreSQL par défaut (plus de chaîne mssql), plus de sources apt "buster" (fin de vie) sur une base bookworm
ARG DB_ENGINE=django.db.backends.postgresql
ENV DB_ENGINE=${DB_ENGINE}
RUN apt-get update \
 && apt-get install -y --no-install-recommends apt-transport-https ca-certificates gettext unixodbc-dev git python3-dev \
 && apt-get upgrade -y \
 && rm -rf /var/lib/apt/lists/*
RUN pip install --upgrade pip && pip install gunicorn

FROM builder AS app
COPY requirements.txt /.
RUN pip install -r requirements.txt
COPY sentry-requirements.txt /.
RUN pip install -r sentry-requirements.txt

RUN mkdir /openimis-be
COPY . /openimis-be
WORKDIR /openimis-be

# CORRIGÉ : les modules sont installés UNE SEULE FOIS, ici, au build, depuis les branches
# déclarées dans l'openimis.json de CET environnement (dev-csu en dev, test-csu en test...).
# Plus aucune installation au démarrage : api et worker exécutent exactement le même code.
RUN python modules-requirements.py openimis.json > modules-requirements.txt \
 && pip install -r modules-requirements.txt -c requirements.txt \
 && pip install pydantic==1.10.0 openpyxl

# Trace de ce qui est embarqué : pour chaque module git, le commit exact (git+...@<sha>)
RUN pip freeze | grep -i openimis > /openimis-be/MODULES.lock && cat /openimis-be/MODULES.lock

# CORRIGÉ : exécution sans root. Le code reste propriété de root (non modifiable par l'application) ;
# seuls le dossier des photos et le dossier openIMIS (création des fichiers de log) sont accessibles en écriture.
RUN useradd --uid 1000 --create-home openimis \
 && mkdir -p /openimis-be/openIMIS/images/insurees \
 && touch /openimis-be/openIMIS/db-queries.log \
 && chown -R openimis:openimis /openimis-be/openIMIS/images \
 && chown openimis:openimis /openimis-be/openIMIS /openimis-be/openIMIS/*.log
USER openimis

WORKDIR /openimis-be/openIMIS
ENTRYPOINT ["/openimis-be/script/entrypoint.sh"]
