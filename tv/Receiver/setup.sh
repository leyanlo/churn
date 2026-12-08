#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p .build/private
cd .build/private
if [[ ! -f server.key ]]; then
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
        -days 3650 -subj /CN=Churn -keyout server.key -out server.pem
fi
if [[ ! -f token ]]; then openssl rand 32 > token; fi
python3 - "$1" "$2" <<'PY'
import hashlib, ipaddress, pathlib, plistlib, re, ssl, sys
ip = ipaddress.IPv4Address(sys.argv[1])
interface = sys.argv[2]
if not ip.is_private or not re.fullmatch(r'[a-zA-Z0-9_.-]+', interface):
    raise ValueError("Expected a LAN address and interface")
cert = ssl.PEM_cert_to_DER_cert(pathlib.Path('server.pem').read_text())
config = dict(host=str(ip), fingerprint=hashlib.sha256(cert).digest(), token=pathlib.Path('token').read_bytes())
pathlib.Path('../Bridge.plist').write_bytes(plistlib.dumps(config))
pathlib.Path('network').write_text(f'ADDRESS={ip}\nINTERFACE={interface}\n')
PY
