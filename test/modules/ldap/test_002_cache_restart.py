import os
import socket

import pytest

from pyhttpd.conf import HttpdConf

AUTH = "Authorization: Basic dXNlcjpwdw==\r\n"


# The shared LDAP cache (LDAPSharedCacheSize, on by default) belongs to one
# generation of the server. A child which is still finishing a request when
# the parent starts the next generation goes on using it.
@pytest.mark.skipif(os.name == "nt", reason="no graceful restart with overlapping children")
class TestLdapCacheRestart:

    @pytest.fixture(autouse=True, scope='class')
    def _class_scope(self, env):
        env.require(env.has_shared_module("ldap"), "mod_ldap not built",
                    dep="mod_ldap")
        env.require(env.has_shared_module("authnz_ldap"), "mod_authnz_ldap not built",
                    dep="mod_authnz_ldap")
        # Nothing listens on that port: every request ends with a 500, but
        # only after a cache for its AuthLDAPURL was looked up or created.
        locations = "\n".join(f"""
            <Location /ldapcacherestart/{name}>
                AuthType Basic
                AuthName {name}
                AuthBasicProvider ldap
                AuthLDAPURL "ldap://127.0.0.1:1/dc={name}?uid"
                Require valid-user
            </Location>""" for name in ("a", "b"))
        conf = HttpdConf(env, extras={
            # With mpm_prefork the signal of a graceful restart interrupts
            # mod_reqtimeout, which then gives up on the rest of a request.
            f"test1.{env.http_tld}": f"""
            RequestReadTimeout header=0 body=0
            {locations}""",
        })
        conf.add_vhost_test1()
        conf.install()
        assert env.apache_restart() == 0

    @staticmethod
    def _begin(env, name):
        """Send all of a request but the empty line which ends it."""
        s = socket.create_connection((env.http_addr, env.http_port), timeout=10)
        s.sendall(f"GET /ldapcacherestart/{name} HTTP/1.1\r\n"
                  f"Host: test1.{env.http_tld}\r\n{AUTH}"
                  "Connection: close\r\n".encode())
        return s

    @staticmethod
    def _finish(s):
        s.sendall(b"\r\n")
        with s, s.makefile("rb") as fd:
            return fd.readline()

    # A cache which is already in use has to survive for the child which
    # finishes a request across a graceful restart.
    def test_ldap_002_01_graceful_restart(self, env):
        assert b" 500 " in self._finish(self._begin(env, "a"))
        known, new = self._begin(env, "a"), self._begin(env, "b")
        assert env.apache_reload() == 0
        assert b" 500 " in self._finish(known)
        assert b" 500 " in self._finish(new)
        # and the next generation has a cache of its own
        for name in ("a", "b"):
            assert b" 500 " in self._finish(self._begin(env, name))

    # Restarting and stopping releases a cache which was used.
    def test_ldap_002_02_restart_and_stop(self, env):
        for restart in (env.apache_hard_restart, env.apache_restart):
            assert b" 500 " in self._finish(self._begin(env, "a"))
            assert restart() == 0
        assert b" 500 " in self._finish(self._begin(env, "a"))
        assert env.apache_stop() == 0
