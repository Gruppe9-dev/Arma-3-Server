"""Offline security/operation regressions. No Discord or SSH connections are made."""

import asyncio
import base64
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from unittest.mock import AsyncMock, patch
import discord

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bot"))
os.environ.update(DISCORD_BOT_TOKEN="test", DISCORD_GUILD_ID="10", BOT_ACCESS_CONFIG="",
                  BOT_SSH_USER="test", BOT_SCRIPTS_PATH="/tmp/Test # Framework", DISCORD_ADMIN_ROLE_IDS="")
from access import AccessPolicy, valid_profile
import config
from jobs import JobRunner, JobStore
import ssh_helper
from cogs.automation import AutomationCog
from presentation import status_embed, parse_mod_summary, job_embed
from cogs.server import ServerCog


def policy():
    return AccessPolicy({"schema_version": 1, "owner_user_ids": ["1"], "guilds": {
        "10": {"profiles": {"main": {"operator_role_ids": ["100"], "viewer_user_ids": ["3"]}}},
        "20": {"profiles": {"friend": {"operator_user_ids": ["2"]}}},
    }})


class AccessTests(unittest.TestCase):
    def test_operator_cannot_cross_guild_or_instance_boundaries(self):
        rules = policy()
        self.assertTrue(rules.allows(20, 2, set(), "start", "friend"))
        self.assertFalse(rules.allows(10, 2, set(), "start", "main"))
        self.assertFalse(rules.allows(20, 2, set(), "stop", "main"))
        self.assertFalse(rules.allows(30, 1, set(), "start", "main"))
        self.assertFalse(rules.allows(None, 1, set(), "start", "main"))

    def test_owner_is_bound_to_allowed_guilds_and_profile_publication(self):
        rules = policy()
        self.assertTrue(rules.is_owner(10, 1))
        self.assertFalse(rules.is_owner(30, 1))
        self.assertFalse(rules.allows(20, 1, set(), "status", "main"))

    def test_viewer_cannot_mutate_or_update_shared_files(self):
        rules = policy()
        self.assertTrue(rules.allows(10, 3, set(), "status", "main"))
        self.assertFalse(rules.allows(10, 3, set(), "stop", "main"))
        self.assertFalse(rules.allows(10, 2, {100}, "update", "main"))
        self.assertTrue(rules.allows(10, 2, {100}, "restart", "main"))

    def test_hostile_profile_names_are_rejected(self):
        for name in ("../main", "main -Force", "_all", "_template", "main\n", "main'", "main;exit", "A", "a" * 65):
            with self.subTest(name=name):
                self.assertFalse(valid_profile(name))

    def test_malformed_or_missing_policy_cannot_fall_back(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "access.json"
            with self.assertRaises(FileNotFoundError):
                AccessPolicy.load(str(path))
            path.write_text('{"schema_version":1,"guilds":{}}')
            with self.assertRaises(ValueError):
                AccessPolicy.load(str(path))
            path.write_bytes(b" " * (256 * 1024 + 1))
            with self.assertRaises(ValueError):
                AccessPolicy.load(str(path))


class CommandTests(unittest.TestCase):
    def test_values_are_encoded_as_data(self):
        value = "C:\\presets\\file' $(Write-Output INJECTED); x.html"
        code = ssh_helper.build_ps_invocation("mods/Import-Preset.ps1", {"PresetFile": value, "Profile": "main"})
        self.assertNotIn("INJECTED", code)
        payload = re.search(r"FromBase64String\('([^']+)'\)", code)[1]
        self.assertEqual(json.loads(base64.b64decode(payload))["PresetFile"], value)

    def test_scripts_and_parameters_are_allowlisted(self):
        for script, args in [("../evil.ps1", {}), ("scripts/Stop-Server.ps1", {"Force": True}),
                             ("scripts/Stop-Server.ps1", {"Profile": "main -Force"}),
                             ("scripts/Start-Server.ps1", {"Profile": "_all"})]:
            with self.assertRaises(ValueError):
                ssh_helper.build_ps_invocation(script, args)

    def test_server_update_accepts_only_known_branch_values(self):
        for branch in ("public", "profiling"):
            with self.subTest(branch=branch):
                code = ssh_helper.build_ps_invocation("setup/Update-Server.ps1", {"Branch": branch})
                payload = re.search(r"FromBase64String\('([^']+)'\)", code)[1]
                self.assertEqual(json.loads(base64.b64decode(payload)), {"Branch": branch})
        for branch in ("", "Public", "development", "unknown", "public -StopFirst", "public; exit", True, 1, None):
            with self.subTest(branch=branch), self.assertRaises(ValueError):
                ssh_helper.build_ps_invocation("setup/Update-Server.ps1", {"Branch": branch})
        for script, parameters in [
            ("scripts/Start-Server.ps1", {"Profile": "main", "Branch": "public"}),
            ("setup/Update-Server.ps1", {"Branch": "public", "StopFirst": True}),
        ]:
            with self.subTest(script=script), self.assertRaises(ValueError):
                ssh_helper.build_ps_invocation(script, parameters)

    @unittest.skipUnless(sys.platform == "linux" and shutil.which("pwsh"), "PowerShell boundary integration test")
    def test_powershell_preserves_values_and_exit_codes(self):
        with tempfile.TemporaryDirectory(prefix="arma-quote-#-") as folder:
            root = Path(folder) / "owner's framework"
            script = root / "mods" / "Import-Preset.ps1"
            script.parent.mkdir(parents=True)
            script.write_text("param([string]$Profile,[string]$PresetFile)\nWrite-Output $PresetFile\nexit 7\n")
            value = "file' $(Write-Output WRONG);.html"
            with patch.object(config, "SCRIPTS_PATH", str(root)):
                ps = ssh_helper.build_ps_invocation("mods/Import-Preset.ps1", {"Profile": "main", "PresetFile": value})
            encoded = base64.b64encode(ps.encode("utf-16-le")).decode()
            result = subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 7, result.stderr)
            self.assertEqual(result.stdout.strip(), value)

    def test_connection_requires_pinned_host_keys(self):
        with patch.object(ssh_helper, "_get_key", return_value="test-key"):
            self.assertEqual(ssh_helper._connection_params()["known_hosts"], config.SSH_KNOWN_HOSTS)
            self.assertIsNotNone(ssh_helper._connection_params()["known_hosts"])

    @unittest.skipUnless(sys.platform == "linux" and shutil.which("pwsh"), "PowerShell error reporting integration test")
    def test_host_error_preserves_location_without_clixml_or_source_text(self):
        with tempfile.TemporaryDirectory(prefix="arma-error-#-") as folder:
            root = Path(folder) / "owner's framework"
            script = root / "scripts" / "Start-Server.ps1"
            script.parent.mkdir(parents=True)
            script.write_text(
                "param([string]$Profile)\n"
                "Write-Host 'Preparing fixture'\n"
                "Write-Warning 'Warning fixture \u00e4'\n"
                "throw [UnauthorizedAccessException]::new('Access denied fixture') # PRIVATE_SOURCE_MARKER\n",
                encoding="utf-8-sig",
            )

            async def execute_locally(command):
                # The generated command consists of fixed flags and a base64
                # payload. Exercise the same invocation used for SSH, no shell.
                result = subprocess.run(command.split(), capture_output=True, text=True, encoding="utf-8", timeout=20)
                return result.returncode, result.stdout + result.stderr

            with patch.object(config, "SCRIPTS_PATH", str(root)), patch.object(ssh_helper, "_exec", side_effect=execute_locally):
                code, output = asyncio.run(ssh_helper.run_ps_file("scripts/Start-Server.ps1", Profile="60th"))
            self.assertEqual(code, 1, output)
            self.assertIn("Preparing fixture", output)
            self.assertIn("Warning fixture \u00e4", output)
            self.assertIn("Host operation failed: Access denied fixture", output)
            self.assertIn(f"At {script}:4", output)
            self.assertIn("Error ID:", output)
            for noise in ("CLIXML", "<Objs", "PRIVATE_SOURCE_MARKER", "FromBase64String", "WriteErrorException"):
                self.assertNotIn(noise, output)

    @unittest.skipUnless(sys.platform == "linux" and shutil.which("pwsh"), "PowerShell output integration test")
    def test_plain_output_preserves_json_and_native_exit_code(self):
        async def execute_locally(command):
            result = subprocess.run(command.split(), capture_output=True, text=True, encoding="utf-8", timeout=20)
            return result.returncode, result.stdout + result.stderr

        with patch.object(ssh_helper, "_exec", side_effect=execute_locally):
            code, output = asyncio.run(ssh_helper.run_ps_command("Write-Output '{\"status\":\"fixture\"}'; exit 7"))
        self.assertEqual(code, 7, output)
        self.assertEqual(json.loads(output), {"status": "fixture"})


class StoreTests(unittest.TestCase):
    def test_restart_records_uncertainty_without_replaying_jobs(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "jobs.db"
            first = JobStore(path)
            job = first.create(10, 2, "main", "start")
            first.mark(job, "running")
            first.save_panel(10, "main", 11, 12)
            first.db.close()
            second = JobStore(path)
            self.assertEqual(second.db.execute("SELECT status FROM jobs WHERE id=?", (job,)).fetchone()[0], "interrupted")
            self.assertEqual(second.panels(), [("10", "main", "11", "12")])
            second.db.close()


def interaction(user, guild):
    response = types.SimpleNamespace(is_done=lambda: False, defer=AsyncMock(), send_message=AsyncMock())
    message = types.SimpleNamespace(edit=AsyncMock(), jump_url="https://discord.test/message")
    member = types.SimpleNamespace(id=user)
    return types.SimpleNamespace(user=member, guild_id=guild, response=response,
                                 channel=types.SimpleNamespace(send=AsyncMock(return_value=message)),
                                 guild=types.SimpleNamespace(fetch_member=AsyncMock(return_value=member)),
                                 edit_original_response=AsyncMock())


class JobTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.store = JobStore(Path(self.folder.name) / "jobs.db")
        self.runner = JobRunner(self.store)

    async def asyncTearDown(self):
        self.store.db.close()
        self.folder.cleanup()

    async def test_operations_from_two_guilds_are_serialized(self):
        active = 0
        maximum = 0

        async def execute(*args, **kwargs):
            nonlocal active, maximum
            active += 1
            maximum = max(maximum, active)
            await asyncio.sleep(0.02)
            active -= 1
            return 0, "done"

        with patch("utils.can_access", return_value=True), patch("ssh_helper.run_ps_file", side_effect=execute):
            codes = await asyncio.gather(
                self.runner.run(interaction(1, 10), "start", "main", "scripts/Start-Server.ps1", Profile="main"),
                self.runner.run(interaction(2, 20), "start", "friend", "scripts/Start-Server.ps1", Profile="friend"),
            )
        self.assertEqual(codes, [0, 0])
        self.assertEqual(maximum, 1)
        self.assertEqual(self.store.db.execute("SELECT COUNT(*) FROM jobs WHERE status='completed'").fetchone()[0], 2)

    async def test_revoked_access_is_checked_before_execution(self):
        with patch("utils.can_access", side_effect=[True, False]), patch("ssh_helper.run_ps_file", new_callable=AsyncMock) as execute:
            code = await self.runner.run(interaction(2, 20), "stop", "friend", "scripts/Stop-Server.ps1", Profile="friend")
        self.assertEqual(code, 1)
        execute.assert_not_awaited()
        self.assertEqual(self.store.db.execute("SELECT status FROM jobs").fetchone()[0], "denied")

    async def test_transport_timeout_is_unknown_not_success(self):
        with patch("utils.can_access", return_value=True), patch("ssh_helper.run_ps_file", return_value=(255, "timeout")):
            await self.runner.run(interaction(2, 20), "start", "friend", "scripts/Start-Server.ps1", Profile="friend")
        self.assertEqual(self.store.db.execute("SELECT status FROM jobs").fetchone()[0], "unknown")

    async def test_job_updates_one_embed_without_public_host_output(self):
        for code, expected in [(0, "Completed"), (1, "Failed"), (255, "Outcome unknown")]:
            request = interaction(2, 20)
            with self.subTest(code=code), patch("utils.can_access", return_value=True), patch(
                "ssh_helper.run_ps_file", return_value=(code, "PRIVATE_HOST_PATH_AND_SECRET")
            ):
                await self.runner.run(request, "start", "friend", "scripts/Start-Server.ps1", Profile="friend")
            request.channel.send.assert_awaited_once()
            queued = request.channel.send.call_args.kwargs["embed"]
            self.assertIn("Queued", queued.fields[1].value)
            edits = request.channel.send.return_value.edit.call_args_list
            self.assertEqual(len(edits), 2)
            self.assertIn("Running", edits[0].kwargs["embed"].fields[1].value)
            self.assertIn(expected, edits[1].kwargs["embed"].fields[1].value)
            for call in [request.channel.send.call_args, *edits]:
                self.assertFalse(call.args)
                self.assertNotIn("content", call.kwargs)
                self.assertNotIn("PRIVATE_HOST", json.dumps(call.kwargs["embed"].to_dict()))

    async def test_mod_job_publishes_counts_for_success_and_failure_but_not_timeout(self):
        for code in (0, 1, 255):
            request = interaction(2, 20)
            data = dict(Mode="sync", Total=2, Current=0, Deployed=1, Pending=0, Excluded=0, Failed=1, NotProcessed=0)
            if code == 0:
                data.update(Deployed=2, Failed=0)
            output = "private host details\nMOD_SYNC_RESULT=" + json.dumps(data)
            with patch("utils.has_admin_auth", return_value=True), patch("ssh_helper.run_ps_file", return_value=(code, output)):
                await self.runner.run(request, "mods-sync", "friend", "mods/Sync-Mods.ps1", owner_only=True, Profile="friend")
            final = request.channel.send.return_value.edit.call_args.kwargs["embed"]
            fields = {field.name: field.value for field in final.fields}
            if code == 255:
                self.assertNotIn("Failed", fields)
            else:
                self.assertEqual(fields["Installed successfully"], str(data["Deployed"]))
                self.assertEqual(fields["Failed"], str(data["Failed"]))
            self.assertNotIn("private host details", json.dumps(final.to_dict()))

    async def test_discord_failure_does_not_erase_completed_host_result(self):
        request = interaction(2, 20)
        message = request.channel.send.return_value
        response = types.SimpleNamespace(status=503, reason="Unavailable")
        message.edit.side_effect = [None, discord.HTTPException(response, "unavailable")]
        with patch("utils.can_access", return_value=True), patch("ssh_helper.run_ps_file", return_value=(0, "done")):
            code = await self.runner.run(request, "start", "friend", "scripts/Start-Server.ps1", Profile="friend")
        self.assertEqual(code, 0)
        self.assertEqual(self.store.db.execute("SELECT status FROM jobs").fetchone()[0], "completed")


class AutomationTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.store = JobStore(Path(self.folder.name) / "jobs.db")
        self.cog = AutomationCog(types.SimpleNamespace(store=self.store, jobs=JobRunner(self.store)))

    async def asyncTearDown(self):
        self.store.db.close()
        self.folder.cleanup()

    async def test_skip_is_not_recorded_as_success(self):
        for reason in ("skipped_active", "skipped_locked"):
            with self.subTest(reason=reason), patch("ssh_helper.run_ps_file", return_value=(0, f"[host] AUTO_UPDATE_RESULT={reason}\r\n")):
                await self.cog._run_update_cycle()
            status = self.store.db.execute("SELECT status FROM jobs ORDER BY id DESC LIMIT 1").fetchone()[0]
            self.assertEqual(status, "skipped")

    async def test_success_requires_the_host_completion_marker(self):
        cases = [(0, "AUTO_UPDATE_RESULT=complete", "completed"),
                 (0, "connection ended without host result", "unknown"),
                 (0, "AUTO_UPDATE_RESULT=failed", "failed"),
                 (1, "AUTO_UPDATE_RESULT=complete", "failed"),
                 (255, "AUTO_UPDATE_RESULT=complete", "unknown")]
        for code, output, expected in cases:
            with self.subTest(code=code, output=output), patch("ssh_helper.run_ps_file", return_value=(code, output)):
                await self.cog._run_update_cycle()
            status = self.store.db.execute("SELECT status FROM jobs ORDER BY id DESC LIMIT 1").fetchone()[0]
            self.assertEqual(status, expected)

    async def test_disabled_configuration_starts_no_scheduler(self):
        with patch.object(config, "AUTO_UPDATE_ENABLED", False), patch("asyncio.create_task") as create:
            await self.cog.cog_load()
        create.assert_not_called()
        self.assertIsNone(self.cog._scheduler_task)

    async def test_failed_attempt_does_not_prevent_next_attempt(self):
        with patch("ssh_helper.run_ps_file", side_effect=[RuntimeError("fixture failure"), (0, "AUTO_UPDATE_RESULT=complete")]):
            await self.cog._run_update_cycle()
            await self.cog._run_update_cycle()
        statuses = self.store.db.execute("SELECT status FROM jobs ORDER BY id").fetchall()
        self.assertEqual(statuses, [("interrupted",), ("completed",)])


class PresentationTests(unittest.TestCase):
    def test_mod_summary_renders_only_valid_aggregate_counts(self):
        data = dict(Mode="check", Total=75, Current=75, Deployed=0, Pending=0, Excluded=0, Failed=0, NotProcessed=0)
        parsed = parse_mod_summary("private log\nMOD_SYNC_RESULT=" + json.dumps(data))
        embed = job_embed(22, "mods-update", "60th", "completed", mod_summary=parsed)
        fields = {field.name: field.value for field in embed.fields}
        self.assertEqual(fields["Up to date"], "75")
        self.assertEqual(fields["Updates available"], "0")
        self.assertEqual(fields["Failed"], "0")
        self.assertIn("No mods were changed", embed.description)
        for invalid in (dict(data, Failed=-1), dict(data, Total=76), dict(data, Current=True), dict(data, Mode="<secret>")):
            self.assertIsNone(parse_mod_summary("MOD_SYNC_RESULT=" + json.dumps(invalid)))
        self.assertIsNone(parse_mod_summary("MOD_SYNC_RESULT=" + "x" * 3000))
        self.assertIsNone(parse_mod_summary("old host has no marker"))

    def test_status_keeps_rpt_mission_when_a2s_responds(self):
        status = dict(Running=True, UptimeSeconds=3661, CpuPercent=12.3, RamMB=2048,
                      PID=123, Processes=3, HeadlessClients=2, Preset="training", Port=2502,
                      Mission="Operation Dagger")
        info = types.SimpleNamespace(player_count=9, max_players=40, map_name="Altis")
        embed = status_embed("60th", status, info)
        fields = {field.name: field.value for field in embed.fields}
        self.assertIn("Online", embed.title)
        self.assertEqual(fields["🎯 Mission (RPT)"], "Operation Dagger")
        self.assertEqual(fields["🗺️ Map"], "Altis")
        self.assertEqual(fields["👥 Players"], "9 / 40")
        self.assertEqual(fields["⚙️ Processes"], "3 total • 2 HC(s)")
        self.assertEqual(fields["⏱️ Uptime"], "1h 01m")
        missing = status_embed("60th", status)
        self.assertNotIn("Offline", missing.title)
        self.assertIn("Query Unavailable", missing.title)
        status["Running"] = False
        offline = status_embed("60th", status, info)
        self.assertIn("Offline", offline.title)
        self.assertNotIn("👥 Players", [field.name for field in offline.fields])

    def test_host_text_cannot_overflow_or_format_embed_fields(self):
        status = dict(Running=True, UptimeSeconds=0, CpuPercent=0, RamMB=0, PID=123,
                      Processes=1, HeadlessClients=0, Preset="default", Port=2502,
                      Mission="@everyone **mission** " + "x" * 5000)
        embed = status_embed("60th", status)
        mission = next(field.value for field in embed.fields if "Mission" in field.name)
        self.assertNotIn("@everyone", mission)
        self.assertIn(r"\*\*mission\*\*", mission)
        self.assertLessEqual(len(mission), 1024)
        self.assertLess(len(embed), 6000)

    def test_update_diagnostic_survives_long_routine_log(self):
        error = "[host] [ERR] Workshop item 3746219164 returned Steam result 9 (FileNotFound)."
        output = "\n".join([error] + [f"[host] Current: @mod_{i}" for i in range(200)] +
                           ["[host] === Sync Incomplete ===", "[host] AUTO_UPDATE_RESULT=failed"])
        filtered = ssh_helper.filter_output(output, 10)
        self.assertIn(error, filtered)
        self.assertIn("AUTO_UPDATE_RESULT=failed", filtered)
        self.assertLessEqual(len(filtered.splitlines()), 11)
        self.assertNotIn("@mod_0\n", filtered)

    def test_early_error_survives_many_nonroutine_lines(self):
        filtered = ssh_helper.filter_output("\n".join(["[ERR] first failure"] +
                    [f"Deployment detail {i}" for i in range(100)] + ["Final summary"]), 5)
        self.assertIn("[ERR] first failure", filtered)
        self.assertIn("Final summary", filtered)


class PanelTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.store = JobStore(Path(self.folder.name) / "jobs.db")
        self.message = types.SimpleNamespace(edit=AsyncMock())
        self.channel = types.SimpleNamespace(guild=types.SimpleNamespace(id=10), get_partial_message=lambda _: self.message)
        self.bot = types.SimpleNamespace(store=self.store, get_channel=lambda _: self.channel)
        self.cog = ServerCog(self.bot)

    async def asyncTearDown(self):
        await self.cog.cog_unload()
        self.store.db.close()
        self.folder.cleanup()

    async def test_confirmed_offline_updates_once_and_stops_polling(self):
        self.store.save_panel(10, "main", 11, 12)
        with patch.object(self.cog, "_snapshot", return_value=(discord.Embed(title="Offline"), False)) as snapshot, patch("cogs.server.asyncio.sleep", new_callable=AsyncMock) as sleep:
            await self.cog._panel_loop(10, "main", 11, 12)
        snapshot.assert_awaited_once_with("main")
        self.message.edit.assert_awaited_once()
        sleep.assert_not_awaited()
        self.assertEqual(len(self.store.panels()), 1)

    async def test_query_failure_is_not_treated_as_offline(self):
        with patch.object(self.cog, "_snapshot", side_effect=[RuntimeError("unreachable"), (discord.Embed(title="Offline"), False)]) as snapshot, patch("cogs.server.asyncio.sleep", new_callable=AsyncMock) as sleep:
            await self.cog._panel_loop(10, "main", 11, 12)
        self.assertEqual(snapshot.await_count, 2)
        sleep.assert_awaited_once_with(30)
        self.assertIn("Status unavailable", self.message.edit.call_args_list[0].kwargs["embed"].title)

    async def test_running_process_with_no_game_query_keeps_polling(self):
        with patch.object(self.cog, "_snapshot", side_effect=[(discord.Embed(title="Query unavailable"), True), (discord.Embed(title="Offline"), False)]), patch("cogs.server.asyncio.sleep", new_callable=AsyncMock) as sleep:
            await self.cog._panel_loop(10, "main", 11, 12)
        sleep.assert_awaited_once_with(30)

    async def test_start_posts_new_panel_and_refreshes_other_allowed_guilds(self):
        self.store.save_panel(10, "main", 11, 12)
        self.store.save_panel(20, "main", 21, 22)
        self.store.save_panel(30, "main", 31, 32)
        self.store.save_panel(10, "other", 41, 42)
        request = interaction(1, 10)
        request.channel.send.return_value.id = 99
        request.channel.send.return_value.channel = types.SimpleNamespace(id=11)
        with patch.object(config, "GUILD_IDS", (10, 20)), patch.object(config, "ACCESS_POLICY", None), patch.object(self.cog, "_track_panel") as track, patch.object(self.cog, "_embed", return_value=discord.Embed(title="Online")):
            await self.cog._ensure_panel(request, "main")
        request.channel.send.assert_awaited_once()
        self.assertEqual(track.call_count, 2)
        track.assert_any_call(10, "main", 11, 99)
        track.assert_any_call(20, "main", 21, 22)
        self.assertIn(("10", "main", "11", "99"), self.store.panels())
        self.assertNotIn(("10", "main", "11", "12"), self.store.panels())


if __name__ == "__main__":
    unittest.main()
