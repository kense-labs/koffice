"""Local concurrency sample only. Process durations include client startup, not LAN latency."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from gate_collaboration import ACTORS, Room, SAVE, SYNC, submission


class ConcurrentRooms(unittest.TestCase):
    def test_independent_documents_and_acknowledged_edits(self):
        roles = ("owner", "edit")
        rounds = 4
        with tempfile.TemporaryDirectory() as directory, ExitStack() as servers:
            root = Path(directory)
            rooms = []
            for index in range(3):
                seed = root / f"source-{index}.md"
                seed.write_text(f"# Room {index}\n", encoding="utf-8")
                folder = root / str(index)
                folder.mkdir()
                room = Room(folder, seed)
                servers.enter_context(room.serving())
                rooms.append(room)

            clients = len(rooms) * len(roles)
            history = [[] for _ in rooms]
            start = time.monotonic()
            with ThreadPoolExecutor(max_workers=clients) as pool:
                for step in range(rounds):
                    barrier = threading.Barrier(clients)
                    pending = []
                    for index, room in enumerate(rooms):
                        for writer, role in enumerate(roles):
                            # Reuse operation IDs across rooms to catch accidental global deduplication.
                            change = submission("md", step * len(roles) + writer)
                            change["text"] = f"[{index}:{step}:{role}]"
                            pending.append(pool.submit(room.client, role, [change], f"{step}-{role}",
                                                       barrier=barrier))
                    states = [future.result()[0]["room"] for future in pending]
                    for index in range(len(rooms)):
                        offset = len(roles) * index
                        pair = states[offset:offset + len(roles)]
                        earlier, later = sorted(pair, key=lambda s: s["revision"])
                        self.assertEqual([earlier["revision"], later["revision"]], [2 * step + 1, 2 * step + 2])
                        self.assertEqual(earlier["versions"][:-1], history[index])
                        self.assertEqual(later["versions"][:-1], earlier["versions"])
                        self.assertCountEqual([v["actor"] for v in later["versions"][-2:]],
                                              [ACTORS[role] for role in roles])
                        history[index] = later["versions"]
            elapsed = time.monotonic() - start
            servers.close()
            for index, room in enumerate(rooms):
                with room.serving():
                    state, saved = room.client("owner", [SYNC, SAVE], "restored")
                    self.assertEqual(state["room"]["versions"], history[index])
                    content = saved.read_text(encoding="utf-8")
                    for other in range(len(rooms)):
                        for step in range(rounds):
                            for role in roles:
                                self.assertEqual(content.count(f"[{other}:{step}:{role}]"), int(other == index))
            print(f"Local sample: {clients * rounds} writes in {elapsed:.3f}s including process launches, "
                  f"{len(rooms)} rooms, {len(roles)} concurrent writers per room, restart verified")


if __name__ == "__main__":
    unittest.main()
