"""Offline tests: no FTPS or HTTP requests."""
import base64
import importlib.util
import io
import json
from pathlib import Path
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("owner_deploy", Path(__file__).with_name("Deploy-OwnerConfig.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

def valid_config():
    modulus = base64.b64encode(b"\xc0" * 256).decode("ascii")
    return {
        "Enabled": True, "Username": "inventory.owner", "Salt": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
        "PasswordHash": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
        "RegistryPublicKey": "<RSAKeyValue><Modulus>" + modulus + "</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>",
    }

class FakeFtps:
    def __init__(self, existing=None, fail_activation=False):
        self.directory = "/"
        self.folders = {"/", "/App_Data"}
        self.files = {} if existing is None else {"/App_Data/" + m.TARGET: existing}
        self.fail_activation = fail_activation

    def pwd(self):
        return self.directory

    def path(self, name):
        return name if name.startswith("/") else self.directory.rstrip("/") + "/" + name

    def cwd(self, name):
        path = self.path(name)
        if path not in self.folders:
            raise m.ftplib.error_perm("550 Directory missing")
        self.directory = path

    def mkd(self, name):
        self.folders.add(self.path(name))

    def nlst(self):
        names = self.folders.union(self.files)
        prefix = self.directory.rstrip("/") + "/"
        return [n for n in names if n.startswith(prefix) and n != prefix and "/" not in n[len(prefix):]]

    def storbinary(self, command, stream):
        name = command.split(" ", 1)[1]
        self.files[self.path(name)] = stream.read()

    def retrbinary(self, command, write):
        name = command.split(" ", 1)[1]
        write(self.files[self.path(name)])

    def rename(self, src, dest):
        if dest == m.TARGET and src.endswith(".tmp") and self.fail_activation:
            raise m.ftplib.error_perm("550 Test activation failure")
        self.files[self.path(dest)] = self.files.pop(self.path(src))

    def delete(self, name):
        del self.files[self.path(name)]

class TestOwnerConfig(unittest.TestCase):
    def test_exact_config_and_no_shared_admin(self):
        valid = valid_config()
        self.assertEqual(json.loads(m.checked_bytes(json.dumps(valid))), valid)
        for key, value in (("Username", "admin"), ("Enabled", False), ("Salt", "YQ=="), ("Password", "not allowed")):
            with self.subTest(field=key), self.assertRaises(ValueError):
                m.checked_bytes(json.dumps(dict(valid, **{key: value})))
        with self.assertRaises(ValueError):
            m.checked_bytes(json.dumps(dict(valid, RegistryPublicKey=valid["RegistryPublicKey"].replace(
                "</RSAKeyValue>", "<D>AA==</D></RSAKeyValue>"))))

    def test_destination_only_allows_scoped_ftps(self):
        m.check_destination("win8083.site4now.net:21", "inventoryftp")
        for server, user in (
            ("win8083.site4now.net", "digitaldivetech-001"),
            ("win8083.site4now.net:22", "inventoryftp"),
            ("win8083.site4now.net/other", "inventoryftp"),
            ("wrong.example", "inventoryftp"),
        ):
            with self.subTest(server=server, user=user), self.assertRaises(ValueError):
                m.check_destination(server, user)

    def test_activates_only_after_denial_probe(self):
        f = FakeFtps()
        with patch.object(m, "prove_web_denial", side_effect=RuntimeError):
            with self.assertRaises(RuntimeError):
                m.deploy(f, b'new')
        self.assertEqual(f.files, {})
        with patch.object(m, "prove_web_denial"):
            m.deploy(f, b'new')
            m.deploy(f, b'new')
        self.assertEqual(f.files, {"/App_Data/" + m.TARGET: b'new'})
        self.assertIn("/App_Data/" + m.REGISTRY, f.folders)

    def test_restores_previous_version_if_activation_fails(self):
        f = FakeFtps(existing=b'old', fail_activation=True)
        with patch.object(m, "prove_web_denial"):
            with self.assertRaises(m.ftplib.error_perm):
                m.deploy(f, b'new')
        self.assertEqual(f.files, {"/App_Data/" + m.TARGET: b'old'})

if __name__ == "__main__":
    unittest.main()
