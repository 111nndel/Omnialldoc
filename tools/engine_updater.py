#!/usr/bin/env python3
"""Check engine and model updates. Stage and pin approved Rust sources."""
import argparse, datetime, json, os, re, shutil, subprocess, sys, tempfile, time, tomllib, urllib.request
from pathlib import Path
from urllib.error import HTTPError, URLError

ROOT=Path(__file__).resolve().parents[1]
LOCK=ROOT/'upstream'/'engines.lock.json'
STAGED=ROOT/'upstream'/'staged'
DJVU='djvu-rs'
DJVU_REPO='https://github.com/matyushkin/djvu-rs.git'
ENGINES=('wordcraft','gridcraft','deckcraft','pdfcraft',DJVU)

def version(tag):
    m=re.fullmatch(r'v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)',tag)
    if not m: raise ValueError('Not a stable version tag: '+str(tag))
    return tuple(map(int,m.groups()))

def config():
    x=json.loads(LOCK.read_text(encoding='utf-8'))
    if x.get('schema_version')!=1 or set(x['engines'])!=set(ENGINES):raise ValueError('Invalid lock file')
    for name,item in x['engines'].items():
        if name == DJVU:
            if item['repo'] != DJVU_REPO or item['tag'] != 'main':
                raise ValueError('Untrusted DjVu source')
        else:
            if item['repo']!=f'https://github.com/storytold/{name}.git':raise ValueError('Untrusted repository')
            version(item['tag'])
        if not re.fullmatch('[a-f0-9]{40}',item['commit']):raise ValueError('Invalid SHA-1')
    return x

def git(*args,cwd=None,timeout=240):
    exe=shutil.which('git') or 'git'
    p=subprocess.run([exe,*args],capture_output=True,text=True,encoding='utf-8',errors='replace',
                     cwd=cwd,timeout=timeout,env={**os.environ,'GIT_TERMINAL_PROMPT':'0'})
    if p.returncode:
        message = 'git failed: ' + p.stderr[-600:]
        if args[0] in ('ls-remote', 'clone', 'fetch') and re.search(
            r'empty reply from server|connection (?:reset|timed out)|early EOF|'
            r'could not resolve host|returned error: (?:429|502|503|504)\b', p.stderr, re.I
        ):
            raise ConnectionError(message)
        raise RuntimeError(message)
    return p.stdout.strip()

def clean_source(folder):
    # Our attestation is metadata, never compiler input. Reject every other untracked file.
    return not git("status","--porcelain","--untracked-files=all","--",".",
                   ":(exclude)ARTOFFICECRAFT_SOURCE_ATTESTATION.json",cwd=folder)

def remote_commit(repo,tag):
    if repo == DJVU_REPO:
        if tag != 'main': raise ValueError('Expected DjVu main')
        sha = git('ls-remote','--heads',repo,'refs/heads/main').split()[0]
        if not re.fullmatch('[a-f0-9]{40}',sha): raise ValueError('Invalid DjVu commit')
        return sha
    version(tag)
    out=git('ls-remote','--tags',repo,f'refs/tags/{tag}',f'refs/tags/{tag}^{{}}')
    items=dict((ln.split()[1],ln.split()[0]) for ln in out.splitlines() if len(ln.split())==2)
    sha=items.get(f'refs/tags/{tag}^{{}}') or items.get(f'refs/tags/{tag}')
    if not sha or not re.fullmatch('[a-f0-9]{40}',sha):raise RuntimeError('Tag not found: '+tag)
    return sha

def latest(name):
    if name == DJVU: return 'main'
    j = _metadata(f'https://api.github.com/repos/storytold/{name}/releases/latest')
    tag=j['tag_name'];version(tag)
    if j.get('prerelease') or j.get('draft'):raise RuntimeError('Unstable release')
    return tag

def _read_remote(url, read):
    """Retry one transient metadata request, never the entire catalog scan."""
    for attempt in range(3):
        try:
            with urllib.request.urlopen(_request(url), timeout=30) as response:
                return read(response)
        except (URLError, TimeoutError, ConnectionError) as error:
            if isinstance(error, HTTPError):
                error.close()
                if error.code not in (408, 429, 500, 502, 503, 504):
                    raise
            if attempt == 2:
                raise
            print(f'Retrying {url} after {error}', file=sys.stderr)
            time.sleep(2 ** (attempt + 1))


def _request(url):
    request = urllib.request.Request(url, headers={'User-Agent': 'Omnialldoc-Update-Check'})
    if request.type == 'https' and request.host == 'api.github.com':
        request.add_header('Accept', 'application/vnd.github+json')
        token = os.environ.get('GH_TOKEN')
        if token:
            request.add_unredirected_header('Authorization', f'Bearer {token}')
    return request


def _metadata(url):
    return _read_remote(url, json.load)


def model_updates():
    """Compare remote content hashes. A newer model card alone is not an upgrade."""
    import offline_models
    import structured_ocr as ocr

    ports = 'https://api.github.com/repos/protei300/RussianDocsOCR-ports'
    commit = _metadata(f'{ports}/git/ref/heads/main')['object']['sha']
    tree = _metadata(f'{ports}/git/trees/{commit}')
    ref = next(item['sha'] for item in tree['tree']
               if item['path'] == 'reference' and item['type'] == 'commit')
    lock = _metadata(f'https://raw.githubusercontent.com/protei300/RussianDocsOCR/{ref}/{ocr.MODEL_LOCK.as_posix()}')
    states = {'RussianDocsOCR': {
        'port': commit, 'reference': ref, 'models': lock['models_version'],
        'state': 'CURRENT' if (commit, ref) == (ocr.RDOCS_PORT_COMMIT, ocr.RDOCS_REFERENCE_COMMIT)
        else 'REVIEW',
    }}
    weights = {f['asset']: f['sha256'] for f in lock['files']}
    catalogs = {}
    releases = {}
    entries = offline_models.load_lock()
    for path in sorted(directory + name for _, directory, names in offline_models.PACK_FILES.values()
                       for name in names):
        item = entries[path]
        if 'url' not in item:
            continue
        match = re.fullmatch(r'https://huggingface[.]co/([^/]+/[^/]+)/resolve/[0-9a-f]{40}/(.+)', item['url'])
        if match:
            repo, name = match.groups()
            if repo not in catalogs:
                catalogs[repo] = _metadata(f'https://huggingface.co/api/models/{repo}?blobs=true')
            catalog = catalogs[repo]
            entry = next((f for f in catalog['siblings'] if f['rfilename'] == name), {})
            digest = entry.get('lfs', {}).get('sha256')
            if not digest and 0 < entry.get('size', 0) <= 1024 * 1024:
                url = f"https://huggingface.co/{repo}/resolve/{catalog['sha']}/{name}"
                verified = _read_remote(url, lambda stream: offline_models.matches(
                    stream, item['size'], item['sha256']))
                digest = item['sha256'] if verified else None
        elif item['url'].startswith('https://github.com/protei300/RussianDocsOCR/releases/download/'):
            tag, name = item['url'].rsplit('/', 2)[-2:]
            digest = weights.get(name)
            if digest is None:
                # Standalone weights can outlive their entries in the document pipeline.
                if tag not in releases:
                    url = f'https://api.github.com/repos/protei300/RussianDocsOCR/releases/tags/{tag}'
                    releases[tag] = {asset['name']: asset for asset in _metadata(url)['assets']}
                asset = releases[tag].get(name, {})
                if asset.get('size') == item['size']:
                    digest = (asset.get('digest') or '').removeprefix('sha256:')
        else:
            raise ValueError(f'Unknown origin for {path}')
        states[path] = {'state': 'CURRENT' if digest == item['sha256'] else 'REVIEW'}
    return states


def check(engine, models=False):
    cfg=config();result={};failed=False
    for name in ENGINES if engine=='all' else (engine,):
        item=cfg['engines'][name]
        try:
            if name == DJVU:
                head = remote_commit(item['repo'], item['tag'])
                state = 'CURRENT' if head == item['commit'] else 'REVIEW'
                result[name] = {'pinned':item['commit'], 'published':head, 'state':state}
                print(f"{name}: {item['commit'][:12]} -> {head[:12]} ({state})")
                continue
            head=latest(name)
            if remote_commit(item['repo'],item['tag'])!=item['commit']:
                raise RuntimeError('Pinned GitHub tag SHA changed; refusing update')
            state='NEW' if version(head)>version(item['tag']) else 'CURRENT'
            result[name]={'pinned':item['tag'],'published':head,'state':state}
            print(f'{name}: {item["tag"]} -> {head} ({state})')
        except Exception as e:
            failed=True;result[name]={'pinned':item['tag'],'error':str(e)}
            print(f'{name}: ERROR {e}',file=sys.stderr)
    data = {'engines': result}
    if models:
        try:
            data['models'] = model_updates()
            for name, item in data['models'].items():
                print(f"{name}: {item['state']}")
        except Exception as error:
            failed = True
            data['models'] = {'error': str(error)}
            print(f'Model check failed: {error}', file=sys.stderr)
    report=ROOT/'upstream'/'reports'/'latest-check.json'
    report.parent.mkdir(exist_ok=True,parents=True)
    report.write_text(json.dumps({'checked_utc':datetime.datetime.now(datetime.timezone.utc).isoformat(),
                        **data},ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print('Report:', report)
    summary = os.environ.get('GITHUB_STEP_SUMMARY')
    if summary:
        with open(summary, 'a', encoding='utf-8') as stream:
            stream.write('### Engine and offline model checks\n\n')
            for group in data.values():
                for name, result in group.items():
                    state = result.get('state', 'ERROR') if isinstance(result, dict) else 'ERROR'
                    stream.write(f'- `{name}` — {state}\n')
                    if state in ('NEW', 'REVIEW'):
                        print(f'::warning::Review upstream changes for {name}')
    return 1 if failed else 0

def cargo_valid(folder,tag):
    item=tomllib.loads((folder/'Cargo.toml').read_text(encoding='utf-8-sig'))
    if tag == 'main':
        if item['package']['name'] != DJVU: raise RuntimeError('Unexpected DjVu package')
        return
    if item['workspace']['package']['version']!=tag[1:]:raise RuntimeError('Cargo version does not match tag')

def stage_one(name, tag):
    # Retry after the failed attempt has cleaned up its temporary directory.
    for attempt in range(3):
        try:
            return _stage_once(name, tag)
        except ConnectionError:
            if attempt == 2:
                raise
            delay = 3 * (attempt + 1)
            print(f'{name}: interrupted download, retrying in {delay}s', file=sys.stderr)
            time.sleep(delay)

def _stage_once(name, tag):
    cfg=config()['engines'][name]
    if name == DJVU and tag not in ('main', 'latest'): raise ValueError('Expected DjVu main')
    sha=cfg['commit'] if name == DJVU and tag == 'main' else remote_commit(cfg['repo'], 'main' if name == DJVU else tag)
    if name == DJVU: tag='main'
    if name != DJVU and tag==cfg['tag'] and sha!=cfg['commit']:raise RuntimeError('Pinned tag moved on GitHub')
    dest=STAGED/name/f'{tag}-{sha[:12]}'
    if dest.exists():
        if git('rev-parse','HEAD',cwd=dest)!=sha or not clean_source(dest):raise RuntimeError('Staged directory is modified')
        cargo_valid(dest,tag);print(f'{name}: staged already: {dest}');return
    dest.parent.mkdir(parents=True,exist_ok=True)
    tmp=Path(tempfile.mkdtemp(prefix='.new-',dir=dest.parent))
    try:
        if name == DJVU:
            git('init','--quiet',cwd=tmp)
            git('fetch','--quiet','--depth','1',cfg['repo'],sha,cwd=tmp,timeout=900)
            git('checkout','--quiet','--detach',sha,cwd=tmp)
        else:
            git('clone','--quiet','--depth','1','--single-branch','--branch',tag,
                cfg['repo'],str(tmp),timeout=900)
        if git('rev-parse','HEAD',cwd=tmp)!=sha:raise RuntimeError('Remote tag changed during download')
        cargo_valid(tmp,tag)
        (tmp/'ARTOFFICECRAFT_SOURCE_ATTESTATION.json').write_text(json.dumps(
             {'repo':cfg['repo'],'tag':tag,'commit':sha},indent=2)+'\n',encoding='utf8')
        tmp.rename(dest)
    finally:
        if tmp.exists():shutil.rmtree(tmp,ignore_errors=True)
    print(f'{name}: staged {tag} {sha[:12]} in {dest}')

def pin(name,tag,approved):
    if not approved:raise ValueError('Use --ack-review after comparing changes and dependencies')
    cfg=config();sha=remote_commit(cfg['engines'][name]['repo'],tag)
    path=STAGED/name/f'{tag}-{sha[:12]}'
    if not path.is_dir() or git('rev-parse','HEAD',cwd=path)!=sha or not clean_source(path):
        raise RuntimeError('Run stage for exact version first')
    cargo_valid(path,tag)
    history=ROOT/'upstream'/'lock-history';history.mkdir(exist_ok=True,parents=True)
    backup=history/f'lock-{datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")}.json'
    shutil.copy2(LOCK,backup)
    cfg['engines'][name].update(tag=tag,commit=sha)
    temporary=LOCK.with_suffix('.json.tmp')
    temporary.write_text(json.dumps(cfg,indent=2,ensure_ascii=False)+'\n',encoding='utf8')
    os.replace(temporary,LOCK)
    print(f'Pinned {name}: {tag}, SHA {sha}; backup {backup}')
    print('This does NOT update compiled .so / APK; Android integration/tests still required.')

def main():
    p=argparse.ArgumentParser(description=__doc__);sub=p.add_subparsers(dest='cmd',required=True)
    sub.add_parser('status')
    c=sub.add_parser('check');c.add_argument('--engine',choices=(*ENGINES,'all'),default='all')
    c.add_argument('--models', action='store_true', help='Also compare offline weights and OCR ports')
    s=sub.add_parser('stage');s.add_argument('--engine',choices=(*ENGINES,'all'),default='all')
    s.add_argument('--latest',action='store_true');s.add_argument('--tag')
    a=sub.add_parser('pin');a.add_argument('--engine',choices=ENGINES,required=True)
    a.add_argument('--tag',required=True);a.add_argument('--ack-review',action='store_true')
    args=p.parse_args()
    try:
        if args.cmd=='status':
            for name,item in config()['engines'].items():print(name,item['tag'],item['commit'])
        elif args.cmd=='check':return check(args.engine, args.models)
        elif args.cmd=='stage':
            if args.tag and args.engine=='all':raise ValueError('Specify only one engine with --tag')
            failed=False
            for name in ENGINES if args.engine=='all' else (args.engine,):
                try:stage_one(name,args.tag or (('latest' if name == DJVU else latest(name)) if args.latest else config()['engines'][name]['tag']))
                except Exception as e: print(f'{name}: ERROR {e}',file=sys.stderr);failed=True
            return 1 if failed else 0
        else:pin(args.engine,args.tag,args.ack_review)
        return 0
    except Exception as e:
        print('ERROR:',e,file=sys.stderr);return 2

if __name__=='__main__':sys.exit(main())
