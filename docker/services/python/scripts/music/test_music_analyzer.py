"""Unit tests for music_analyzer.py — the result it prints."""

import json
import numpy as np
import pytest
from music_analyzer import FFMPEG_EXTS, _tempo_bpm, _track_name, audio_duration, ffmpeg_input, load_audio, to_json


def test_numpy_numbers_are_printed_as_plain_numbers():
    result = {"tracks": [{"program": np.int64(33), "note_count": 12}],
              "tempo": {"bpm": np.float64(92.5)},
              "is_drum": np.bool_(False)}
    assert json.loads(to_json(result)) == {
        "tracks": [{"program": 33, "note_count": 12}],
        "tempo": {"bpm": 92.5},
        "is_drum": False,
    }


def test_numpy_arrays_are_printed_as_lists():
    assert json.loads(to_json({"beats": np.array([0.5, 1.0])})) == {"beats": [0.5, 1.0]}


def test_a_value_json_cannot_carry_is_still_refused():
    with pytest.raises(TypeError):
        to_json({"file": object()})


def test_a_track_name_written_in_shift_jis_is_read_as_text():
    assert _track_name("\u30d4\u30a2\u30ce".encode("cp932").decode("latin-1")) == "\u30d4\u30a2\u30ce"


def test_a_track_name_written_in_utf8_is_read_as_text():
    assert _track_name("\u30d4\u30a2\u30ce".encode("utf-8").decode("latin-1")) == "\u30d4\u30a2\u30ce"


def test_a_latin1_track_name_is_kept():
    assert _track_name("Fl\u00f6te  ") == "Fl\u00f6te"


def test_a_missing_track_name_is_empty():
    assert _track_name(None) == ""


def test_a_tempo_found_is_kept_to_one_decimal():
    assert _tempo_bpm(np.float64(119.96)) == 120.0


def test_no_steady_beat_gives_no_tempo():
    assert _tempo_bpm(np.float64(0.0)) is None


def test_ffmpeg_reads_a_file_as_the_format_of_its_extension_and_from_files_only():
    for ext, fmt in {".m4a": "mov", ".aac": "aac", ".wma": "asf"}.items():
        assert ffmpeg_input("/data/take" + ext, ext) == [
            "-protocol_whitelist", "file,pipe", "-f", fmt, "-i", "/data/take" + ext]
    assert FFMPEG_EXTS == {".m4a", ".aac", ".wma"}


def test_every_ffmpeg_and_ffprobe_run_is_given_the_file_that_way(monkeypatch):
    import subprocess
    runs = []

    def run(command, **_kwargs):
        runs.append(command)
        return subprocess.CompletedProcess(command, 1, stdout=b"", stderr=b"")

    monkeypatch.setattr(subprocess, "run", run)
    with pytest.raises(RuntimeError):
        load_audio("/data/take.m4a", ".m4a")
    monkeypatch.setattr(subprocess, "run", lambda command, **_k: runs.append(command) or subprocess.CompletedProcess(
        command, 0, stdout="", stderr=""))
    assert audio_duration("/data/take.wma", ".wma") == 0.0

    assert [command[0] for command in runs] == ["ffmpeg", "ffprobe"]
    for command, (path, ext) in zip(runs, [("/data/take.m4a", ".m4a"), ("/data/take.wma", ".wma")]):
        given = ffmpeg_input(path, ext)
        assert command.count("-i") == 1
        start = command.index("-protocol_whitelist")
        assert command[start:start + len(given)] == given
