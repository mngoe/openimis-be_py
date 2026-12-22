# syntax=docker/dockerfile:1
# =============================================================================
# openIMIS backend AMG / Comores — image durcie v2 (même principe que CSU Cameroun)
#   - construite depuis CE dépôt, sur la branche de l'environnement
#     (develop-comores → DEV, test-comores → TEST, main-comores → LIVE)
#   - modules installés AU BUILD depuis openimis.json ; liste exacte figée dans /openimis-be/MODULES.lock
#   - PostgreSQL uniquement ; aucun code monté à l'exécution ; utilisateur non root (uid 10001)
#   - module "report" CONSERVÉ (reportcomores en dépend) : le build échoue s'il manque
# Repris du rebuild-kit (nov./déc. 2026), en service sur DEV et LIVE.
# =============================================================================
ARG PYTHON_IMAGE=python:3.10-bookworm

FROM ${PYTHON_IMAGE} AS builder
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1 \
    DB_ENGINE=django.db.backends.postgresql
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates gettext git libpq-dev python3-dev \
 && apt-get upgrade -y \
 && rm -rf /var/lib/apt/lists/*
RUN pip install --upgrade pip && pip install gunicorn

FROM builder AS app
COPY requirements.txt /.
RUN pip install -r requirements.txt
ARG SENTRY_DSN
RUN test -z "$SENTRY_DSN" || pip install -r sentry-requirements.txt

# --- Code copié dans l'image ---------------------------------------------------
RUN mkdir /openimis-be
COPY . /openimis-be
WORKDIR /openimis-be

# L'entrypoint du dépôt réinstalle les modules et copie des correctifs à chaque démarrage :
# tout est fait ici, au build, puis retiré de l'entrypoint.
RUN rm -f services.py script/services.py
RUN sed -i -E '/^[[:space:]]*#?[[:space:]]*(pip install|pip uninstall|python modules-requirements\.py|cp script\/|python manage\.py compilemessages)/d' script/entrypoint.sh \
 && bash -n script/entrypoint.sh
RUN ! grep -n -E 'pwn|pip |curl |wget |cp script|setsid|nohup' script/entrypoint.sh \
 || (echo "ERREUR: script/entrypoint.sh contient une commande interdite" && exit 1)
RUN ! grep -n -E 'pwn|_PWN|subprocess' openIMIS/server.py \
 || (echo "ERREUR: indicateur de porte dérobée dans server.py" && exit 1)
RUN ! ls -a /openimis-be /openimis-be/script | grep -iE 'pwn|\.bak' \
 || (echo "ERREUR: fichiers pwn/.bak dans le contexte de build" && exit 1)
RUN chmod 0555 script/entrypoint.sh

# --- Modules : depuis openimis.json de la branche (OPENIMIS_CONF_JSON vide → le fichier est lu) ---
RUN python modules-requirements.py openimis.json > modules-requirements.txt \
 && pip uninstall -r modules-requirements.txt -y && pip install -r modules-requirements.txt \
 && pip freeze | grep -i openimis > /openimis-be/MODULES.lock \
 && cat /openimis-be/MODULES.lock

# Correctifs fhir.resources (échec du build si la structure ne correspond pas)
RUN set -e; d=$(python -c "import fhir.resources,os;print(os.path.dirname(fhir.resources.__file__))"); \
    cp script/fhirtypes.py "$d/fhirtypes.py"; \
    cp script/DSTU2fhirtypes.py "$d/DSTU2/fhirtypes.py"; \
    cp script/R4Bfhirtypes.py "$d/R4B/fhirtypes.py"; \
    cp script/STU3fhirtypes.py "$d/STU3/fhirtypes.py"
# Correctif reportbro
RUN set -e; d=$(python -c "import reportbro,os;print(os.path.dirname(reportbro.__file__))"); \
    cp script/reportbro.py "$d/reportbro.py"

WORKDIR /openimis-be/openIMIS

# policy_notification interroge la base à l'import du modèle : appelable à la place (même comportement).
# À corriger dans le dépôt du module ; ignoré si le correctif y est déjà.
RUN P=$(python -c "import importlib.util as u; print(u.find_spec('policy_notification').submodule_search_locations[0])")/models.py \
 && sed -i 's/default=get_first_or_default_language().code/default=lambda: get_first_or_default_language().code/' "$P" \
 && grep -n "get_first_or_default_language" "$P"

RUN NO_DATABASE=True python manage.py compilemessages -x zh_Hans
RUN NO_DATABASE=True python manage.py collectstatic --clear --noinput

# Cache des polices fpdf (.pkl) généré AU BUILD : à l'exécution, le code est en lecture seule
# et fpdf écrit ce cache à côté du .ttf au premier rendu PDF (OSError: Read-only file system).
# Les .pkl présents dans le dépôt sont supprimés : ce sont des pickles, on ne charge que ceux produits ici.
RUN rm -f /openimis-be/openIMIS/fonts/*.pkl \
 && python -c "import glob; from fpdf import FPDF; p=FPDF(); p.add_page(); fs=sorted(glob.glob('/openimis-be/openIMIS/fonts/*.[tT][tT][fF]')); [(p.add_font('f%d' % i, '', f, uni=True), p.set_font('f%d' % i, '', 10), p.cell(0, 5, 'AMG Comores éàç €', ln=1)) for i, f in enumerate(fs)]; p.output(dest='S'); n=len(glob.glob('/openimis-be/openIMIS/fonts/*.pkl')); print(len(fs), 'polices,', n, 'fichiers cache'); assert n >= 2 * len(fs)"

# --- Contrôles : module report présent --------------------------------------
RUN python -c "import importlib.util as u; assert u.find_spec('reportbro') is not None, 'reportbro manquant'"
RUN NO_DATABASE=True python manage.py shell -c "from django.apps import apps; labels={a.label for a in apps.get_app_configs()}; assert 'report' in labels, 'module report absent'; print('OK: module report present')"

# --- Utilisateur non root -----------------------------------------------------
ARG WRITABLE_DIRS="media logs bankImports FamilyImports csImports images/insurees"
RUN groupadd -g 10001 app \
 && useradd -u 10001 -g app -M -s /usr/sbin/nologin app \
 && for d in ${WRITABLE_DIRS}; do mkdir -p "/openimis-be/openIMIS/$d" && chown -R app:app "/openimis-be/openIMIS/$d"; done
RUN chown -R app:app /openimis-be
RUN ln -sf /tmp/db-queries.log /openimis-be/openIMIS/db-queries.log

USER 10001:10001
ENTRYPOINT ["/openimis-be/script/entrypoint.sh"]
