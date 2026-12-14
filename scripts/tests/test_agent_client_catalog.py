import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
spec = importlib.util.spec_from_file_location('agent_client_catalog', SCRIPTS / 'agent_client_catalog.py')
catalog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(catalog)


class AgentClientCatalogTests(unittest.TestCase):
    def test_native_packages_require_exact_publisher_platform_and_integrity(self):
        digest = 'sha512-' + catalog.base64.b64encode(bytes(64)).decode()
        for provider in ['claude', 'codex']:
            package = catalog.PACKAGES[provider] + ('-darwin-arm64' if provider == 'claude' else '')
            version = '99.0.0' + ('-darwin-arm64' if provider == 'codex' else '')
            url = f'https://registry.npmjs.org/{package}/-/{package.rsplit("/", 1)[-1]}-{version}.tgz'
            document = {'name': package, 'version': version, 'os': ['darwin'], 'cpu': ['arm64'],
                        'dist': {'tarball': url, 'integrity': digest}}
            with patch.object(catalog, 'metadata', return_value=document):
                self.assertEqual(catalog.release(provider, '99.0.0')['archiveURL'], url)
            document['cpu'] = ['x64']
            with patch.object(catalog, 'metadata', return_value=document):
                with self.assertRaises(ValueError):
                    catalog.release(provider, '99.0.0')

    def test_prereleases_and_path_injection_are_rejected_before_fetching(self):
        with patch.object(catalog, 'metadata') as read:
            for version in ['99.0.0-beta.1', '99.0.0/../../other', '99.0', '099.0.0']:
                with self.assertRaises(ValueError):
                    catalog.release('codex', version)
            read.assert_not_called()

    def test_probe_completes_only_for_matching_successful_initialization(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / 'client'
            path.write_text('#!/usr/bin/python3\nimport json,os,sys\n'
                            'assert os.path.isdir(os.environ["CODEX_HOME"])\n'
                            'r=json.loads(sys.stdin.readline())\n'
                            'print(json.dumps({"id":r["id"],"result":{}}),flush=True)\n')
            path.chmod(0o755)
            catalog.probe('codex', str(path))
            path.write_text('#!/usr/bin/python3\nimport json,sys\nr=json.loads(sys.stdin.readline())\n'
                            'print(json.dumps({"id":r["id"],"error":{}}),flush=True)\n')
            with self.assertRaisesRegex(ValueError, 'refused'):
                catalog.probe('codex', str(path))


if __name__ == '__main__':
    unittest.main()
