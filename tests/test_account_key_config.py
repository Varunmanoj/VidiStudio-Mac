import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from script.bundle_account_config import bundle

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'engine'))
import billing_account


class AccountKeyConfigTests(unittest.TestCase):
    def test_source_and_frozen_engine_use_the_publisher_key(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config = root / 'Config'
            engine = root / 'engine'
            config.mkdir()
            engine.mkdir()
            source = config / 'firebase-auth-web-key.txt'
            key = 'AIza' + 'x' * 35
            source.write_text(key + '\n')
            with patch.object(billing_account, '__file__', str(engine / 'billing_account.py')):
                self.assertEqual(billing_account.firebase_auth_key(), key)
                bundle(config, engine)
                source.unlink()
                with patch.object(sys, 'frozen', True, create=True):
                    self.assertEqual(billing_account.firebase_auth_key(), key)
                    bundle(config, engine)
                    with self.assertRaisesRegex(ValueError, 'sign-in configuration'):
                        billing_account.firebase_auth_key()

    def test_packaging_rejects_extra_data_without_disclosing_it(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / 'firebase-auth-web-key.txt'
            source.write_text('AIza' + 'x' * 35 + '\nfixture-private-data')
            with self.assertRaises(SystemExit) as error:
                bundle(root, root / 'bundle')
            self.assertEqual(str(error.exception), 'Invalid publisher Firebase Auth web key in Config.')
