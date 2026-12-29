"""Locate native dependencies from the Flutter build's resolved package set."""
import json
from pathlib import Path
import sys
from urllib.parse import urljoin, urlsplit
from urllib.request import url2pathname


def package_root(name, root):
    config = root / '.dart_tool/package_config.json'
    packages = json.loads(config.read_bytes())['packages']
    uri = next(p['rootUri'] for p in packages if p['name'] == name)
    location = urlsplit(urljoin(config.resolve().as_uri(), uri))
    if location.scheme != 'file' or location.netloc:
        raise ValueError(f'Expected a local package directory for {name}')
    return Path(url2pathname(location.path))


if __name__ == '__main__':
    print(package_root(sys.argv[1], Path(__file__).resolve().parents[2]))
