"""Resolve approved git commits to Cargo path dependencies.

This script does not fetch or execute downloaded source code.
It refuses dirty or mismatched upstream checkouts, including untracked compiler
inputs. All six adapters use the exact approved commits.
"""
from engine_updater import config, clean_source
import json
import re
import subprocess
import sys
import tomllib
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
LOCK=ROOT/'upstream'/'engines.lock.json'
CARGO=ROOT/'native'/'artoffice_core'/'Cargo.toml'
def git(path,*args):
    return subprocess.check_output(['git','-C',str(path),*args],text=True,
                                   stderr=subprocess.STDOUT).strip()

PATCH_BEGIN = '# BEGIN ArtOfficeCraft reviewed PDF dependency patches'
PATCH_END = '# END ArtOfficeCraft reviewed PDF dependency patches'


def pdf_patch_block(folder, cargo_base):
    """Keep the decoder fixes shipped by the exact reviewed PdfCraft source."""
    manifest = tomllib.loads((folder / 'Cargo.toml').read_text(encoding='utf-8-sig'))
    patches = manifest.get('patch', {}).get('crates-io', {})
    lines = [PATCH_BEGIN, '[patch.crates-io]']
    hayro = ('hayro', 'hayro-interpret', 'hayro-syntax', 'hayro-cmap', 'hayro-postscript', 'hayro-jbig2')
    for name in (*hayro, 'lopdf', 'vello_common', 'vello_cpu'):
        entry = patches.get(name)
        if not isinstance(entry, dict):
            raise RuntimeError(f'{name}: missing upstream patch')
        if (
            name in hayro
            and set(entry) == {'git', 'rev'}
            and entry['git'] == 'https://github.com/storytold/craft-libs'
            and isinstance(entry['rev'], str)
            and re.fullmatch(r'[a-f0-9]{40}', entry['rev'])
        ):
            lines.append(f"{name} = {{ git = {json.dumps(entry['git'])}, rev = {json.dumps(entry['rev'])} }}")
            continue
        if set(entry) != {'path'}:
            raise RuntimeError(f'{name}: upstream patch changed; review required')
        target = (folder / entry['path']).resolve()
        if not target.is_relative_to(folder.resolve()):
            raise RuntimeError('Upstream patch escapes the reviewed source')
        package = tomllib.loads((target / 'Cargo.toml').read_text(encoding='utf-8-sig'))['package']
        if package.get('name') != name:
            raise RuntimeError('Upstream patch package name mismatch')
        relative = target.relative_to(folder.resolve()).as_posix()
        lines.append(f'{name} = {{ path = {json.dumps(cargo_base + relative)} }}')
    # WordCraft and DeckCraft use the same Krilla tree (6c1d73c19243).
    # Its print and metadata APIs are missing in the registry release.
    lines.append('krilla = { git = "https://github.com/storytold/craft-libs", rev = "c7f3ca30aba60683533097983e3a3a18eace6348" }')
    return '\n'.join([*lines, PATCH_END])


def install_patch_block(cargo, block):
    pattern = re.escape(PATCH_BEGIN) + r'.*?' + re.escape(PATCH_END)
    if cargo.count(PATCH_BEGIN) != cargo.count(PATCH_END) or cargo.count(PATCH_BEGIN) > 1:
        raise RuntimeError('Malformed managed dependency patch section')
    remaining = re.sub(pattern, '', cargo, flags=re.S)
    if '[patch.crates-io]' in remaining:
        raise RuntimeError('Unmanaged Cargo patches require review')
    return remaining.rstrip() + '\n\n' + block + '\n'


def main():
    pins=config()['engines']
    for name in pins:
        v=pins[name]
        assert re.fullmatch(r'v\d+\.\d+\.\d+',v['tag'])
        assert re.fullmatch(r'[0-9a-f]{40}',v['commit'])
        folder=ROOT/'upstream'/'staged'/name/(v['tag']+'-'+v['commit'][:12])
        if not folder.is_dir():
            print(f'{name}: source not staged. Run stage-rust-engines.ps1 first.', file=sys.stderr)
            return 2
        if git(folder,'rev-parse','HEAD')!=v['commit']:
            raise RuntimeError(f'{name}: commit mismatch; refusing build')
        if not clean_source(folder):
            raise RuntimeError(f'{name}: modified or untracked source files; refusing build')
        print(f'{name}: {v["tag"]} {v["commit"][:12]} verified')
    cargo=CARGO.read_text(encoding='utf-8')
    crates = {
        'wordcraft': ('doc','docx','docbin','formats','pdf','layout','render'),
        'gridcraft': ('core','model','xlsx','calc','numfmt','engine'),
        'deckcraft': ('model','pptx','ppt','format','pdf'),
        'pdfcraft': ('cos','model','annot','edit','forms','crypt','redact','sign','fonts','organize','render'),
        'djvu-rs': ('',),
        'ebook-rs': ('',),
    }
    roots = {}
    for engine, parts in crates.items():
        pin = pins[engine]
        root = f"../../upstream/staged/{engine}/{pin['tag']}-{pin['commit'][:12]}"
        roots[engine] = root
        for part in parts:
            crate = f'{engine}-{part}' if part else engine
            path = root + (f'/crates/{part}' if part else '')
            cargo,count = re.subn(
                r'(?m)^('+re.escape(crate)+r'\s*=\s*\{\s*path\s*=\s*")[^"]+',
                lambda match: match.group(1)+path, cargo)
            if count != 1: raise RuntimeError('Missing Cargo path for '+crate)
    pdf=pins['pdfcraft']
    pdfroot = ROOT/'upstream'/'staged'/'pdfcraft'/(pdf['tag']+'-'+pdf['commit'][:12])
    cargo = install_patch_block(cargo, pdf_patch_block(pdfroot, roots['pdfcraft']+'/'))
    CARGO.write_text(cargo,encoding='utf-8')
    print('Synchronized all native engines to approved commits')
    return 0

if __name__=='__main__':
    raise SystemExit(main())
