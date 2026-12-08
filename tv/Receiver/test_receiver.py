import asyncio
import base64
import json
import unittest

from receiver import BLOCK, PIPE_LIMIT, NowPlaying, relay


class RelayTest(unittest.IsolatedAsyncioTestCase):
    async def test_split_audio_survives_an_idle_heartbeat_and_truncated_disconnect(self):
        async def connected(reader, writer):
            try:
                await relay(reader, writer)
            except asyncio.IncompleteReadError:
                writer.close()
                await writer.wait_closed()

        async with await asyncio.start_server(connected, "127.0.0.1", 0) as server:
            client, source = await asyncio.open_connection(*server.sockets[0].getsockname())
            pcm = bytes(range(256)) * 30
            source.write(pcm[:731])
            self.assertEqual(await asyncio.wait_for(client.readexactly(1), 3), b"\0")
            source.write(pcm[731:])
            source.write_eof()
            expected = b"\1" + pcm[:BLOCK] + b"\1" + pcm[BLOCK:2 * BLOCK]
            self.assertEqual(await asyncio.wait_for(client.read(), 3), expected)
            source.close()
            await source.wait_closed()

    async def test_track_updates_are_atomic_and_never_reuse_the_last_artist(self):
        await self.check_metadata([
            (b"ssncmdst", b""), (b"coreasar", b"Artist"), (b"coreminm", "Café".encode()),
            (b"ssncmden", b""), (b"ssncmdst", b""), (b"coreasal", b"Album"),
            (b"ssncmden", b""), (b"ssncmdst", b""), (b"coreminm", b"Next"),
            (b"ssncmden", b""), (b"ssncpend", b""),
        ], [{"title": "Café", "artist": "Artist"}, {"title": "Next"}, {}])

    async def test_early_artwork_and_wrapping_progress_survive_the_wire(self):
        picture = bytes(range(256)) * 400  # Bigger than the default pipe and 16-bit frames.
        await self.check_metadata([
            (b"ssncpcst", b"42"), (b"ssncPICT", picture),
            (b"ssncprgr", b"4294923196/0/88200"),
            (b"ssncmdst", b"42"), (b"coreminm", b"Start"),
            (b"coreastm", (3000).to_bytes(4, "big")), (b"ssncmden", b"42"),
            (b"ssncprgr", b"0/inf/0"), (b"ssncprgr", b"0/0/0"),
            (b"ssncprgr", b"0/88200/132300.0"), (b"ssncaend", b""),
        ], [{"elapsed": 1, "duration": 3}, {"title": "Start", "duration": 3, "elapsed": 1},
            picture, {"elapsed": 2, "duration": 3}, {}])

    async def test_untimed_picture_precedes_new_title_after_previous_track_progress(self):
        await self.check_metadata([
            (b"ssncmdst", b"0"), (b"coreminm", b"One"), (b"ssncmden", b"0"),
            (b"ssncprgr", b"0/4365900/4410000"),
            (b"ssncpcst", b""), (b"ssncPICT", b"new cover"),
            (b"ssncmdst", b"4410000"), (b"coreminm", b"Two"),
            (b"coreastm", (180000).to_bytes(4, "big")), (b"ssncmden", b"4410000"),
            (b"ssncpend", b""),
        ], [{"title": "One"}, {"elapsed": 99, "duration": 100},
            {"title": "Two", "duration": 180}, b"new cover", {}])

    async def test_previous_progress_does_not_follow_a_skip_or_an_equal_duration_track(self):
        for stamp, next_stamp, duration in [(b"0", b"2205500", None), (b"", b"", 100)]:
            with self.subTest(stamp=stamp):
                length = [(b"coreastm", (duration * 1000).to_bytes(4, "big"))] if duration else []
                fields = {"duration": duration} if duration else {}
                await self.check_metadata([
                    (b"ssncmdst", stamp), (b"coreminm", b"One"), *length, (b"ssncmden", stamp),
                    (b"ssncprgr", b"0/2205000/4410000"),
                    (b"ssncmdst", next_stamp), (b"coreminm", b"Two"), *length, (b"ssncmden", next_stamp),
                    (b"ssncprgr", b"2205500/2249600/6615500"),
                ], [{"title": "One", **fields}, {"elapsed": 50, "duration": 100},
                    {"title": "Two", **fields}, {"elapsed": 1, "duration": 100}])

    async def test_matching_cover_inside_metadata_group_follows_the_title(self):
        await self.check_metadata([
            (b"ssncmdst", b"123"), (b"coreminm", b"One"),
            (b"ssncpcst", b"123"), (b"ssncPICT", b"cover"), (b"ssncmden", b"123"),
        ], [{"title": "One"}, b"cover"])

    async def check_metadata(self, items, frames):
        async def connected(reader, writer):
            pipe = asyncio.StreamReader(limit=PIPE_LIMIT)
            for tag, data in items:
                pipe.feed_data(f"<item><type>{tag[:4].hex()}</type><code>{tag[4:].hex()}</code>"
                               f"<length>{len(data)}</length>".encode())
                if data:
                    pipe.feed_data(b'\n<data encoding="base64">\n' + base64.b64encode(data) + b"</data>")
                pipe.feed_data(b"</item>\n")
            pipe.feed_eof()
            try:
                await NowPlaying(writer).read(pipe)
            except asyncio.IncompleteReadError:
                pass
            writer.close()
            await writer.wait_closed()

        async with await asyncio.start_server(connected, "127.0.0.1", 0) as server:
            client, source = await asyncio.open_connection(*server.sockets[0].getsockname())
            for expected in frames:
                if isinstance(expected, bytes):
                    self.assertEqual(await client.readexactly(1), b"\x03")
                    size = int.from_bytes(await client.readexactly(4), "big")
                    self.assertEqual(await client.readexactly(size), expected)
                    continue
                self.assertEqual(await client.readexactly(1), b"\x02")
                size = int.from_bytes(await client.readexactly(2), "big")
                self.assertEqual(json.loads(await client.readexactly(size)), expected)
            self.assertEqual(await client.read(), b"")
            source.close()
            await source.wait_closed()
