"""Regression checks for portable desktop package validation. No installed app required."""
from contextlib import contextmanager
from io import BytesIO
from pathlib import Path
import stat
import sys
import unittest
import zipfile

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'script'))
try:
    import package_assistant_plugin as package
finally:
    sys.path.pop(0)


@contextmanager
def archive(*names, mode=stat.S_IFREG):
    data = BytesIO()
    with zipfile.ZipFile(data,'w') as z:
        for name in names:
            # Encode literal backslashes after serializing so Windows does
            # not sanitize the negative test case before the reader sees it.
            info = zipfile.ZipInfo(name.replace('\\','~'))
            info.create_system = 3
            info.external_attr = (mode | 0o644) << 16
            z.writestr(info,b'example')
    raw = data.getvalue()
    for name in names:
        if '\\' in name:
            encoded = name.encode('utf-8')
            raw = raw.replace(encoded.replace(b'\\',b'~'),encoded)
    with zipfile.ZipFile(BytesIO(raw)) as z:
        yield z,len(raw)


class AssistantPackages(unittest.TestCase):
    def test_listing_and_brand(self):
        version = package.check(package.SOURCE)
        self.assertRegex(version,r'^\d+\.\d+\.\d+$')
        self.assertAlmostEqual(package.contrast('#FFFFFF','#000000'),21)
        self.assertEqual(package.contrast('#212121','#212121'),1)
        with self.assertRaises(ValueError):
            package.contrast('invalid','#ffffff')

    def test_paths_and_regular_file_types(self):
        with archive('plugin.json','server/vidistudio-mcp','server/vidistudio-mcp.exe') as args:
            package.validate_archive(*args)
        for names in [('server/File','server/file'),('É','E\u0301'),('assets','Assets/icon.png'),
                      ('/absolute',),('a/../b',),('a/./b',),('a//b',),('C:/file',),('a\\file',),
                      ('trailing ',),('a/'*20+'b',)]:
            with self.subTest(names=names), archive(*names) as args, self.assertRaises(ValueError):
                package.validate_archive(*args)
        with archive('symlink',mode=stat.S_IFLNK) as args, self.assertRaises(ValueError):
            package.validate_archive(*args)

    def test_lengths_checked_before_reading_members(self):
        with archive('runtime') as (z,size):
            with self.assertRaises(ValueError):
                package.validate_archive(z,100_000_001)
            z.getinfo('runtime').file_size = 100 * 1024**2 + 1
            with self.assertRaises(ValueError):
                package.validate_archive(z,size)
        with archive(*[f'file{i}' for i in range(6)]) as (z,size):
            for info in z.infolist():
                info.file_size = 90 * 1024**2
            with self.assertRaises(ValueError):
                package.validate_archive(z,size)
