#!/bin/bash
# shellcheck disable=SC2015  # assertions « A && ok || ko » voulues : ko arrête le script
# Antivirus pour de vrai : l'image ClamAV, le démarrage et la limite de mémoire du compose, interrogés comme le fait l'API (INSTREAM).
# Fichier sain, virus d'essai EICAR nu, dans un .docx et dans un PDF, fichier de 50 Mo (laboratoire), fichier trop gros, dix envois ensemble.
# Usage : tests/tester-antivirus.sh   → ANTIVIRUS_TEST_OK   (Docker avec Compose, python3 ; une à trois minutes de chargement)
#   CLAMAV_IMAGE=clamav/clamav-debian:1.4   poste Apple Silicon : l'image de production n'existe que pour Intel/AMD
set -euo pipefail
ICI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; C="wisal-antivirus-$$"; T="$(mktemp -d)"
trap 'docker rm -f -v "$C" >/dev/null 2>&1 || true; rm -rf "$T"' EXIT
ok() { printf '  ok  %s\n' "$*"; }
ko() { printf '  KO  %s\n' "$*" >&2; docker logs "$C" 2>&1 | tail -n 15 >&2; exit 1; }
docker compose -f "$ICI/../dokploy/docker-compose.yml" config --no-interpolate --format json > "$T/compose.json"
python3 -I - "$T" <<'P'
import json, sys
d = sys.argv[1] + '/'; s = json.load(open(d + 'compose.json', encoding='utf-8'))['services']['clamav']
open(d + 'image', 'w').write(s['image']); open(d + 'memoire', 'w').write(str(s['deploy']['resources']['limits']['memory']))
assert s['entrypoint'][:2] == ['/bin/sh', '-c'], 'démarrage du compose changé : adapter cet essai'
open(d + 'demarrage', 'w').write(s['entrypoint'][2].replace('$$', '$'))
P
IMAGE="${CLAMAV_IMAGE:-$(cat "$T/image")}"; MEM="$(cat "$T/memoire")"
echo "Démarrage ($IMAGE, $MEM)"
docker run -d --name "$C" --security-opt no-new-privileges:true --memory "$MEM" -p 127.0.0.1::3310 --entrypoint /bin/sh "$IMAGE" -c "$(cat "$T/demarrage")" >/dev/null
debut=$SECONDS; pret=0
while [ $((SECONDS - debut)) -lt 300 ]; do docker exec "$C" clamdcheck.sh >/dev/null 2>&1 && { pret=1; break; }; [ "$(docker inspect -f '{{.State.Running}}' "$C")" = true ] || break; sleep 2; done
[ $pret = 1 ] && ok "prêt en $((SECONDS - debut)) s, sonde de santé du compose verte" || ko "ClamAV ne démarre pas"
PORT="$(docker port "$C" 3310 | head -1 | sed 's/.*://')"
python3 -I - "$PORT" <<'P' || ko "analyse"
import io, os, socket, struct, sys, time, zipfile
from concurrent.futures import ThreadPoolExecutor
port = int(sys.argv[1])
def analyser(b):
    s = socket.create_connection(('127.0.0.1', port), 120); s.settimeout(120); r = b''
    try:
        s.sendall(b'zINSTREAM\0')
        for i in range(0, len(b), 65536): m = b[i:i + 65536]; s.sendall(struct.pack('>I', len(m)) + m)
        s.sendall(b'\0\0\0\0')
    except OSError: pass  # coupé par ClamAV au-delà de la limite : la réponse, si elle existe, est lue ensuite
    try:
        while (x := s.recv(4096)): r += x
    except OSError: pass
    return r.decode(errors='replace')
# Virus d'essai standard, sans danger ; écrit en deux morceaux pour que ce script ne soit pas lui-même signalé
eicar = (r'X5O!P%@AP[4\PZX54(P^)7CC)7}$' + 'EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*').encode()
z = io.BytesIO()
with zipfile.ZipFile(z, 'w', zipfile.ZIP_DEFLATED) as f: f.writestr('[Content_Types].xml', '<Types/>'); f.writestr('word/embeddings/piece.bin', eicar)
pdf = b'%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[]/Count 0>>endobj\n'
joint = pdf + b'3 0 obj<</Type/EmbeddedFile/Length %d>>stream\n' % len(eicar) + eicar + b'\nendstream endobj\ntrailer<</Root 1 0 R>>\n%%EOF'
faux = 0
def voir(nom, b, attendu):
    global faux
    t = time.time(); r = analyser(b); bon = attendu(r); faux += not bon
    print(f"  {'ok ' if bon else 'KO '} {nom} : {r.strip(chr(0)).strip() or 'connexion coupée'} ({time.time() - t:.1f} s)")
sain, virus = (lambda r: r.strip('\0').endswith('OK')), (lambda r: 'FOUND' in r)
voir('PDF sain', pdf + b'trailer<</Root 1 0 R>>\n%%EOF', sain)
voir('virus nu', eicar, virus); voir('virus dans un .docx', z.getvalue(), virus); voir('virus joint à un PDF', joint, virus)
voir('50 Mo sains', os.urandom(50 * 1024 * 1024), sain)
voir('61 Mo : jamais déclaré sain', bytes(61 * 1024 * 1024), lambda r: not sain(r) and not virus(r))
with ThreadPoolExecutor(10) as p: r = list(p.map(analyser, [eicar if i % 2 else os.urandom(4 * 1024 * 1024) for i in range(10)]))
bon = all(virus(x) if i % 2 else sain(x) for i, x in enumerate(r)); faux += not bon
print(f"  {'ok ' if bon else 'KO '} dix envois ensemble : cinq virus trouvés, cinq fichiers sains")
sys.exit(1 if faux else 0)
P
[ "$(docker inspect -f '{{.State.OOMKilled}}{{.State.Running}}' "$C")" = falsetrue ] && ok "toujours en marche, mémoire : $(docker stats --no-stream --format '{{.MemUsage}}' "$C")" || ko "ClamAV arrêté par manque de mémoire"
echo ANTIVIRUS_TEST_OK
