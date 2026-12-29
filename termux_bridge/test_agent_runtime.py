import os
import tempfile
import unittest

TEST_HOME = tempfile.mkdtemp(prefix="kali-agent-test-")
os.environ["AGENT_HOME"] = TEST_HOME
os.environ["KALI_SERVER_TOKEN"] = "unit-test-token"

import agent_runtime


class RuntimeDatabaseTests(unittest.TestCase):
    def setUp(self):
        agent_runtime.init_db()
        with agent_runtime.connect_db() as db:
            db.execute("DELETE FROM events")
            db.execute("DELETE FROM jobs")

    def test_running_jobs_become_interrupted_after_restart(self):
        with agent_runtime.connect_db() as db:
            db.execute(
                "INSERT INTO jobs(id,command,status,created_at,updated_at) VALUES(?,?,?,?,?)",
                ("job-running", "echo test", "running", 1.0, 1.0),
            )
        agent_runtime.init_db()  # Simulate the runtime starting after a crash.
        with agent_runtime.connect_db() as db:
            row = db.execute("SELECT status FROM jobs WHERE id='job-running'").fetchone()
        self.assertEqual(row["status"], "interrupted")

    def test_trace_id_is_persisted_and_returned_in_events(self):
        now = 2.0
        with agent_runtime.connect_db() as db:
            db.execute(
                "INSERT INTO jobs(id,command,status,created_at,updated_at,trace_id) VALUES(?,?,?,?,?,?)",
                ("job-trace", "echo trace", "queued", now, now, "trace-example-123"),
            )
        event = agent_runtime.record_event("job-trace", "queued", "queued")
        self.assertEqual(event.get("trace_id"), "trace-example-123")
        self.assertEqual(event["payload"].get("trace_id"), "trace-example-123")

    def test_task_events_are_persisted(self):
        with agent_runtime.connect_db() as db:
            db.execute(
                "INSERT INTO jobs(id,command,status,created_at,updated_at) VALUES(?,?,?,?,?)",
                ("job-event", "echo test", "queued", 1.0, 1.0),
            )
        event = agent_runtime.record_event("job-event", "queued", "queued")
        with agent_runtime.connect_db() as db:
            row = db.execute(
                "SELECT event_type,message FROM events WHERE job_id='job-event'"
            ).fetchone()
        self.assertEqual(row["event_type"], event["type"])
        self.assertEqual(row["message"], "queued")


if __name__ == "__main__":
    unittest.main()
