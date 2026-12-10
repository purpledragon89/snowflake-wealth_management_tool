"""File names, byte-identical gzip, atomic writes and manifests."""

import gzip
from datetime import date

from wealth_pipeline import delivery

DAY = date(2026, 12, 7)


def test_stage_path_has_source_entity_date_and_version():
    assert (
        delivery.stage_path("yahoo", "prices", DAY, 1, "csv.gz")
        == "yahoo/prices/2026-12-07/prices_2026-12-07_v1.csv.gz"
    )


def test_csv_gz_is_byte_identical_and_has_no_timestamp():
    first = delivery.csv_gz_bytes(["a", "b"], [["1", "x,y"], ["2", ""]])
    second = delivery.csv_gz_bytes(["a", "b"], [["1", "x,y"], ["2", ""]])
    assert first == second
    assert first[4:8] == b"\x00\x00\x00\x00"  # the gzip header's modification time
    assert gzip.decompress(first) == b'a,b\n1,"x,y"\n2,\n'


def test_write_atomic_leaves_only_the_file(tmp_path):
    path = tmp_path / "a" / "b.csv.gz"
    delivery.write_atomic(path, b"one")
    delivery.write_atomic(path, b"two")
    assert path.read_bytes() == b"two"
    assert [p.name for p in path.parent.iterdir()] == ["b.csv.gz"]


def test_manifest_round_trips(tmp_path):
    files = (
        delivery.DeliveredFile("yahoo/prices/2026-12-07/prices_2026-12-07_v1.csv.gz", "prices", DAY, 1, 104),
        delivery.DeliveredFile("yahoo/actions/2026-12-07/actions_2026-12-07_v1.csv.gz", "actions", DAY, 1, 0),
    )
    manifest = delivery.Manifest("yahoo", DAY, files)
    path = delivery.write_manifest(tmp_path, manifest)
    assert path == tmp_path / "manifests" / "yahoo" / "2026-12-07.json"
    assert delivery.read_manifest(tmp_path, "yahoo", DAY) == manifest


def test_a_date_counts_as_written_only_with_its_manifest_and_every_file(tmp_path):
    files = (delivery.DeliveredFile("yahoo/prices/2026-12-07/prices_2026-12-07_v1.csv.gz", "prices", DAY, 1, 1),)
    assert not delivery.is_written(tmp_path, "yahoo", DAY)
    delivery.write_manifest(tmp_path, delivery.Manifest("yahoo", DAY, files))
    assert not delivery.is_written(tmp_path, "yahoo", DAY)  # the file it lists is missing
    delivery.write_atomic(tmp_path / files[0].stage_path, b"x")
    assert delivery.is_written(tmp_path, "yahoo", DAY)
    assert delivery.read_manifest(tmp_path, "yahoo", date(2026, 12, 8)) is None
