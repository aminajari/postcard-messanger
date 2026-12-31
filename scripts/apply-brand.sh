#!/usr/bin/env bash
# Build the branded web app (one UI for desktop and mobile) from the FluffyChat image.
set -Eeuo pipefail
cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.."
IMAGE=ghcr.io/krille-chan/fluffychat:latest

rm -rf web.new
id=$(docker create "$IMAGE")
trap 'docker rm "$id" >/dev/null' EXIT
docker cp "$id:/usr/share/nginx/html/." web.new

python3 - <<'PY'
import json, pathlib, re, shutil
web = pathlib.Path('web.new')
def env(path):
    lines = pathlib.Path(path).read_text().splitlines()
    return dict(l.strip().split('=', 1) for l in lines if '=' in l and not l.startswith('#'))
brand = env('branding/brand.env')
name = brand['BRAND_NAME'].strip().strip('"\'')
color = brand['BRAND_COLOR'].strip().strip('"\'')
if not name or not re.fullmatch(r'#[0-9A-Fa-f]{6}', color):
    raise SystemExit('brand.env needs BRAND_NAME and BRAND_COLOR=#RRGGBB')
host = env('web.env')['MATRIX_HOST']

(web/'config.json').write_text(json.dumps({'applicationName': name, 'defaultHomeserver': host,
    'presetHomeserver': host, 'colorSchemeSeedInt': int('FF' + color[1:], 16)}, ensure_ascii=False, indent=2))

manifest = json.loads((web/'manifest.json').read_text())
manifest.update(name=name, short_name=name, description=name, theme_color=color, orientation='any')
(web/'manifest.json').write_text(json.dumps(manifest, ensure_ascii=False, indent=2))

logo = pathlib.Path('branding/logo.png')
targets = [web/'favicon.png', *web.glob('icons/Icon-*.png'), *web.glob('assets/assets/logo/**/*.png')]
for target in targets:
    shutil.copyfile(logo, target)

def patch(file, old, new):
    text = file.read_text()
    if old not in text:
        print(f'WARNING: {file.name}: {old!r} not found; the upstream image changed.')
    file.write_text(text.replace(old, new))

index = web/'index.html'
safe = name.replace('&', '&amp;').replace('<', '&lt;').replace('"', '&quot;')
patch(index, '<title>FluffyChat</title>', f'<title>{safe}</title>')
patch(index, 'content="FluffyChat"', f'content="{safe}"')
patch(index, 'content="The cutest messenger in the Matrix network."', f'content="{safe}"')
# Load the renderer and fonts from this server, so users never need to reach Google.
patch(index, '_flutter.buildConfig = {', '_flutter.buildConfig = {"useLocalCanvasKit":true,')
patch(index, 'useColorEmoji: true', 'useColorEmoji: true, fontFallbackBaseUrl: "/gfonts/"')
PY

chmod -R a+rX web.new
rm -rf web
mv web.new web
