"""Checks tools/make_report.py's redaction with made-up names: python tools/test_make_report.py"""
import os, tempfile, unittest

import make_report as m

KEY = '0123456789ABCDEF0123456789abcdef'


def red():
    return m.Redactor([r'C:\Users\Jane Doe'], ['jdoe', 'Jane Doe'], ['JANES-PC'], [KEY], ['Solaire'])


class Redaction(unittest.TestCase):
    def check(self, text, *gone):
        out = red().text(text)
        for g in gone:
            self.assertNotIn(g.lower(), out.lower(), out)
        return out

    def test_home_in_every_spelling(self):
        for p in (r'C:\Users\Jane Doe\game', 'C:/Users/Jane Doe/game', r'c:\\users\\jane doe\\game',
                  r'C:\/Users\/Jane Doe\/game'):
            self.assertIn('game', self.check(p, 'jane', 'doe'))

    def test_other_profiles(self):
        self.check('/Users/somebody/Library/x', 'somebody')
        self.check(r'D:\Users\Old Account\iso\ds.iso', 'Old Account')
        self.check('/home/someone', 'someone')

    def test_names_alone(self):
        self.assertEqual(red().text('user=jdoe host=janes-pc.local'), 'user=%USERNAME% host=%COMPUTERNAME%.local')
        self.check('report_JDOE_1.txt by Jane Doe', 'jdoe', 'jane doe')
        self.check(r'\\nas-of-jane\share\ds.iso', 'nas-of-jane')
        self.check('name Solaire', 'solaire')

    def test_keys(self):
        self.check('key ' + KEY, KEY)
        self.check('riv 0x' + 'AB' * 32, 'AB' * 8)
        self.check('iso_extract.py x.iso get --key deadbeef', 'deadbeef')
        self.check('DSR_KEY=shortkey', 'shortkey')

    def test_left_alone(self):
        for s in ('/dev_hdd0/home/00000001/savedata', 'jdoexyz', 'job_F78892CDA94E44F0 lr=0x00D08F98',
                  r'\\?\C:\x', 'C:/Users/Public/x'):
            self.assertEqual(red().text(s), s)

    def test_what_the_game_logs_about_the_player(self):
        self.assertEqual(red().text('[cellOskDialog] typed "Big "Lodge" (9 chars)'),
                         '[cellOskDialog] typed "<name>" (9 chars)')
        self.check('[cellOskDialog] Initial text: "Big Lodge"', 'Lodge')
        self.check('[sceNp] Init(poolSize=1, username="Zed99")', 'Zed99')
        self.check('[psnr] connected to my.host.net:3000 as "Zed99" (x), seen from 81.2.3.4, p2p port 1',
                   'Zed99', '81.2.3.4', 'my.host.net')
        self.check('[sceNpMatching2] room 5: OtherGuy joined as member 2', 'OtherGuy')
        self.check('[sceNpMatching2] signaling: member 2 (OtherGuy) at 10.1.2.3:9', 'OtherGuy', '10.1.2.3')
        self.check('  extra=DSR_NAME=Big Lodge', 'Lodge')
        self.check('mail a.b+c@example.co.uk', 'example.co')
        self.check(r'%HOME%\OneDrive - Contoso Ltd\x', 'Contoso')

    def test_env_hides_keys_and_name(self):
        lines = '\n'.join(m.env_lines({'DSR_KEY': KEY, 'PS3_RIF_KEY': 'abc', 'DSR_NAME': 'Bob', 'DSR_60FPS': '1',
                                       'PATH': 'x'}))
        self.assertIn('DSR_60FPS=1', lines)
        for gone in (KEY, 'abc', 'Bob', 'PATH'):
            self.assertNotIn(gone, lines)

    def test_dump_same_length(self):
        data = (b'MDMP' + r'C:\Users\Jane Doe\a.exe'.encode('utf-16-le') + b'\0\0JANES-PC\0' +
                rb'E:\Users\zed\b.dll' + KEY.encode())
        out = red().binary(data)
        self.assertEqual(len(out), len(data))
        for gone in ('Jane Doe', 'JANES-PC', 'zed', KEY):
            self.assertNotIn(gone.encode(), out)
            self.assertNotIn(gone.encode('utf-16-le'), out)
        self.assertIn('a.exe'.encode('utf-16-le'), out)

    def test_capped_log_keeps_head_and_tail_lines(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, 'log.txt')
            with open(p, 'wb') as f:
                f.write(b'first\n' + b'middle jdoe\n' * 1000 + b'last\n')
            out = m.read_capped(p, 100, 100)
        self.assertTrue(out.startswith('first\n'))
        self.assertTrue(out.endswith('last\n'))
        self.assertIn('bytes left out', out)
        self.assertLess(len(out), 300)
        self.assertNotIn('jdoe', red().text(out))


if __name__ == '__main__':
    unittest.main()
