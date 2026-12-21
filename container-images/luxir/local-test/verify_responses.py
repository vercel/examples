"""Stdlib-only JSON assertion helper for local-test/smoke-test.sh."""
import json
import sys


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: verify_responses.py <check-name> <json-file>", file=sys.stderr)
        return 2

    check_name, path = sys.argv[1], sys.argv[2]
    with open(path, "r", encoding="utf-8") as fh:
        data = json.load(fh)

    if check_name == "health":
        assert data.get("status") == "ok", f"unexpected health payload: {data}"
    elif check_name == "fulltext":
        ids = [d["id"] for d in data.get("docs", [])]
        assert ids == ["b1", "b2"], f"expected ['b1', 'b2'], got {ids}"
    elif check_name == "knn":
        docs = data.get("docs", [])
        assert len(docs) == 2, f"expected 2 docs, got {len(docs)}"
        assert docs[0]["id"] == "b1", f"expected b1 ranked #1, got {docs[0]}"
        assert docs[0].get("_score_", 0) > docs[1].get("_score_", 0), f"scores not ordered: {docs}"
    elif check_name == "facets":
        buckets = {b["val"]: b for b in data.get("ops", {}).get("by_genre", {}).get("buckets", [])}
        assert "sci-fi" in buckets and buckets["sci-fi"]["count"] == 2, f"bad sci-fi bucket: {buckets}"
        assert abs(buckets["sci-fi"]["avg_price"] - 13.0) < 0.01, f"bad avg_price: {buckets}"
        assert "fantasy" in buckets and buckets["fantasy"]["count"] == 1, f"bad fantasy bucket: {buckets}"
        assert abs(buckets["fantasy"]["avg_price"] - 18.0) < 0.01, f"bad fantasy avg_price: {buckets}"
    elif check_name == "ndjson_search":
        ids = [d["id"] for d in data.get("docs", [])]
        assert ids == ["b4"], f"expected ['b4'], got {ids}"
    elif check_name == "stats":
        totals = data.get("totals", {})
        assert totals.get("live_docs") == 4, f"expected 4 live_docs, got {totals}"
    else:
        raise ValueError(f"unknown check: {check_name}")

    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except AssertionError as exc:
        print(f"assertion failed: {exc}", file=sys.stderr)
        raise SystemExit(1)
