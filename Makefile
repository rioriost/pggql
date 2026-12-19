# SPDX-License-Identifier: MIT

CONTAINER ?= container
IMAGE ?= pggql-dev:pg18
PG_IMAGE ?= docker.io/library/postgres:18.7-bookworm
IMAGE_PG19 ?= pggql-dev:pg19
PG19_IMAGE ?= docker.io/library/postgres:19.0-bookworm
RUNTIME_IMAGE ?= rioriost/pggql:pg18
RUNTIME_IMAGE_PG19 ?= rioriost/pggql:pg19
TEST_BASE_IMAGE ?=
AGE_IMAGE ?= pggql-age:pg18-age1.8.0
NEO4J_IMAGE ?= docker.io/library/neo4j:5.26.33-community
NEO4J_BENCH_IMAGE ?= pggql-neo4j-bench:5.26.33
TX_PGGQL_IMAGE ?= pggql-transaction:pg18
TX_AGE_IMAGE ?= pggql-transaction:pg18-age1.8.0
CPUS ?= 2
MEMORY ?= 2g
BENCH_NODES ?= 8192
BENCH_FANOUT ?= 4096
BENCH_SAMPLES ?= 10
SHORTEST_WIDTH ?= 16
SHORTEST_WARMUP ?= 10
SHORTEST_SAMPLES ?= 30
SHORTEST_BFS ?= auto
SHORTEST_LAYER_EXPAND ?= auto
SHORTEST_DIRECTION ?= out
SHORTEST_BACKGROUND ?= 0
SHORTEST_REACHABLE ?= 0
SHORTEST_AGE_CACHE_PROBE ?= off
SNB_PARAMETERS ?= 8
SNB_WARMUP ?= 2
SNB_SAMPLES ?= 6
SNB_SUITE ?= core
SNB_SCALE ?= 0.1
SNB_PGGQL_EDGE_INDEXES ?= off
LSQB_WARMUP ?= 2
LSQB_SAMPLES ?= 6
LSQB_SCALE ?= 0.1
LSQB_PGGQL_EDGE_INDEXES ?= off
LSQB_PGGQL_PROFILE ?= off
LSQB_PGGQL_JOIN_MODE ?= default
LSQB_PGGQL_WORK_MEM_MB ?=
LSQB_PGGQL_FIXED_LEAF_COUNT ?= auto
PATTERN_WIDTH ?= 16
PATTERN_WARMUP ?= 10
PATTERN_SAMPLES ?= 30
TX_WARMUP ?= 120
TX_SAMPLES ?= 1200
TX_PGGQL_EDGE_INDEXES ?= off

FRAMA_C ?= frama-c
FRAMA_C_MACHDEP ?= x86_64
UNICODE_DATA_DIR ?=

container_test = env CONTAINER="$(CONTAINER)" PG_IMAGE="$(PG_IMAGE)" \
	CPUS="$(CPUS)" MEMORY="$(MEMORY)" TEST_BASE_IMAGE="$(TEST_BASE_IMAGE)" \
	sh tools/run-container-test.sh

# pgxnclient invokes the top-level makefile with PG_CONFIG.
.DEFAULT_GOAL := $(if $(PG_CONFIG),all,help)
.PHONY: all install installcheck clean uninstall
all install installcheck clean uninstall:
	$(MAKE) -f Makefile.pgxs $@

.PHONY: help image image-pg19 runtime-image runtime-image-pg19 test-runtime-image test-base-image dist-pgxn dist-deb test test-pg19 test-formal test-formal-engine test-unicode test-uca test-frama-c bench-expand bench-rls compare-images compare-bench-images compare-smoke bench-shortest bench-shortest-rls bench-snb bench-lsqb bench-analytics bench-patterns bench-transactions psql shell

help:
	@printf '%s\n' \
		'make image  Build the PostgreSQL 18 development image with Apple Container' \
		'make image-pg19  Build the PostgreSQL 19 development image with Apple Container' \
		'make runtime-image  Build the production Docker Hub runtime image for PostgreSQL 18' \
		'make runtime-image-pg19  Build the production Docker Hub runtime image for PostgreSQL 19' \
		'make test-runtime-image  Build and smoke-test both PG18 and PG19 production runtime images' \
		'make dist-pgxn  Build a PGXN-compliant distribution zip archive (pggql-<version>.zip)' \
		'make dist-deb  Build Debian binary packages (.deb) for PostgreSQL 18 and 19' \
		'make test-base-image TEST_BASE_IMAGE=...  Keep a PostgreSQL toolchain image for repeated tests' \
		'make test   Run SQL, isolation, and recovery suites; remove the temporary image unless reusing TEST_BASE_IMAGE' \
		'make test-pg19  Run SQL, isolation, and recovery suites against PostgreSQL 19' \
		'make test-formal  Build the Lean reference specification and examples' \
		'make test-formal-engine  Compare Lean path witnesses with a disposable PostgreSQL engine' \
		'make test-unicode UNICODE_DATA_DIR=...  Check Unicode 16.0/17.0 normalization, case mapping, XID, and digits' \
		'make test-uca UNICODE_DATA_DIR=...  Check ICU root comparison (CLDR 46/Unicode 16 or CLDR 48/Unicode 17)' \
		'make test-frama-c  Check the ACSL frame contract with Frama-C WP and Z3' \
		'make bench-expand  Compare indexed and chunk expansion in a disposable container' \
		'make bench-rls  Measure node and edge row security in a disposable container' \
		'make compare-images  Prepare Linux ARM64 Neo4j and Apache AGE images' \
		'make compare-smoke   Check equivalent shortest-path cases in Neo4j and Apache AGE' \
		'make bench-shortest  Compare warm bounded shortest-path latency across all three engines' \
		'make bench-shortest-rls  Measure node and edge RLS cost for fixed-endpoint BFS' \
		'make bench-snb  Compare an LDBC SNB Interactive v1 read subset (SNB_SCALE=0.1, 0.3 or 1)' \
		'make bench-lsqb  Compare an LSQB read subset (LSQB_SCALE=0.1 or example)' \
		'make bench-analytics  Compare BI-style aggregations on the LSQB projection (LSQB_SCALE=0.1 or example)' \
		'make bench-patterns  Compare synthetic read patterns across all three engines' \
		'make bench-transactions  Compare committed graph transactions at 1, 4 and 8 connections' \
		'make psql   Open psql against a disposable, socket-only database' \
		'make shell  Open a shell in the development image (no database started)'

image:
	$(CONTAINER) build --file Containerfile --tag "$(IMAGE)" \
		--build-arg "PG_IMAGE=$(PG_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .

image-pg19:
	$(CONTAINER) build --file Containerfile --tag "$(IMAGE_PG19)" \
		--build-arg "PG_IMAGE=$(PG19_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .

runtime-image:
	$(CONTAINER) build --file Dockerfile --tag "$(RUNTIME_IMAGE)" \
		--build-arg "PG_IMAGE=$(PG_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .

runtime-image-pg19:
	$(CONTAINER) build --file Dockerfile --tag "$(RUNTIME_IMAGE_PG19)" \
		--build-arg "PG_IMAGE=$(PG19_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .

test-runtime-image: runtime-image runtime-image-pg19
	CONTAINER="$(CONTAINER)" CPUS="$(CPUS)" MEMORY="$(MEMORY)" \
		sh tools/test-runtime-image.sh "$(RUNTIME_IMAGE)"
	CONTAINER="$(CONTAINER)" CPUS="$(CPUS)" MEMORY="$(MEMORY)" \
		sh tools/test-runtime-image.sh "$(RUNTIME_IMAGE_PG19)"

test-base-image:
	CONTAINER="$(CONTAINER)" PG_IMAGE="$(PG_IMAGE)" \
		sh tools/build-test-base-image.sh "$(TEST_BASE_IMAGE)"

dist-pgxn:
	sh tools/build-pgxn-archive.sh

dist-deb:
	CONTAINER="$(CONTAINER)" PG_IMAGE="$(PG_IMAGE)" sh tools/build-deb-package.sh 18
	CONTAINER="$(CONTAINER)" PG_IMAGE="$(PG19_IMAGE)" sh tools/build-deb-package.sh 19

test:
	$(container_test)

test-pg19:
	env CONTAINER="$(CONTAINER)" PG_IMAGE="$(PG19_IMAGE)" \
		CPUS="$(CPUS)" MEMORY="$(MEMORY)" TEST_BASE_IMAGE="$(TEST_BASE_IMAGE)" \
		sh tools/run-container-test.sh

test-formal:
	cd formal && lake build --wfail

test-formal-engine: test-formal
	@set -eu; sql=$$(cd formal && lake env lean --run PggqlFormalTests.lean); \
		printf '%s\n' "$$sql" | $(container_test) psql -X -q -v ON_ERROR_STOP=1

test-unicode:
	@test -n "$(UNICODE_DATA_DIR)" || { echo 'Set UNICODE_DATA_DIR to the Unicode 16.0 (PG18) or 17.0 (PG19) UCD directory.' >&2; exit 1; }
	python3 tools/gen-unicode-xid.py --check < "$(UNICODE_DATA_DIR)/DerivedCoreProperties.txt"
	python3 test/unicode/normalization.py "$(UNICODE_DATA_DIR)" \
		$(container_test) psql -X -qAt -v ON_ERROR_STOP=1

test-uca:
	@test -n "$(UNICODE_DATA_DIR)" || { echo 'Set UNICODE_DATA_DIR to the CLDR 46 and Unicode 16.0 corpus directory.' >&2; exit 1; }
	PYTHONDONTWRITEBYTECODE=1 python3 test/unicode/collation.py "$(UNICODE_DATA_DIR)" \
		$(container_test) psql -X -qAt -v ON_ERROR_STOP=1

test-frama-c:
	"$(FRAMA_C)" -machdep "$(FRAMA_C_MACHDEP)" -wp -wp-fct put_varint -wp-rte \
		-rte-no-pointer-call -wp-prover z3 -wp-timeout 10 -wp-par 2 -wp-cache none \
		formal/frama-c/adjacency_varint_wp.c \
		-then -report-classify -report-unclassified-unknown ERROR

bench-expand bench-rls: image
	$(CONTAINER) run --rm --cpus "$(CPUS)" --memory "$(MEMORY)" "$(IMAGE)" \
		sh tools/test-container.sh psql -X -q --csv -v ON_ERROR_STOP=1 \
		-v nodes="$(BENCH_NODES)" -v fanout="$(BENCH_FANOUT)" -v samples="$(BENCH_SAMPLES)" \
		-f tools/$@.sql

compare-images:
	$(CONTAINER) build --file tools/Containerfile.age --platform linux/arm64 --tag "$(AGE_IMAGE)" \
		--build-arg "PG_IMAGE=$(PG_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .
	$(CONTAINER) image pull --platform linux/arm64 "$(NEO4J_IMAGE)"

compare-smoke: compare-images
	$(CONTAINER) run --rm --network none --platform linux/arm64 --interactive --cpus "$(CPUS)" --memory "$(MEMORY)" \
		"$(AGE_IMAGE)" sh tools/test-container.sh psql -X -qAt -v ON_ERROR_STOP=1 < tools/compare-age.sql
	$(CONTAINER) run --rm --network none --platform linux/arm64 --interactive --cpus "$(CPUS)" --memory "$(MEMORY)" \
		--user neo4j --entrypoint /bin/bash "$(NEO4J_IMAGE)" -s < tools/compare-neo4j.sh

compare-bench-images: image compare-images
	$(CONTAINER) build --file tools/Containerfile.neo4j-bench --platform linux/arm64 --tag "$(NEO4J_BENCH_IMAGE)" \
		--build-arg "NEO4J_IMAGE=$(NEO4J_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .

bench-shortest: compare-bench-images
	CONTAINER="$(CONTAINER)" SHORTEST_BFS="$(SHORTEST_BFS)" SHORTEST_BACKGROUND="$(SHORTEST_BACKGROUND)" \
		SHORTEST_REACHABLE="$(SHORTEST_REACHABLE)" \
		SHORTEST_AGE_CACHE_PROBE="$(SHORTEST_AGE_CACHE_PROBE)" SHORTEST_LAYER_EXPAND="$(SHORTEST_LAYER_EXPAND)" \
		sh tools/bench-shortest.sh compare "$(IMAGE)" "$(CPUS)" "$(MEMORY)" \
		"$(SHORTEST_WIDTH)" "$(SHORTEST_WARMUP)" "$(SHORTEST_SAMPLES)" "$(AGE_IMAGE)" "$(NEO4J_BENCH_IMAGE)"

bench-snb: compare-bench-images
	CONTAINER="$(CONTAINER)" python3 tools/bench-snb.py "$(IMAGE)" "$(AGE_IMAGE)" "$(NEO4J_BENCH_IMAGE)" \
		"$(CPUS)" "$(MEMORY)" --suite "$(SNB_SUITE)" --scale "$(SNB_SCALE)" \
		--pggql-edge-indexes "$(SNB_PGGQL_EDGE_INDEXES)" \
		--parameters "$(SNB_PARAMETERS)" --warmup "$(SNB_WARMUP)" --samples "$(SNB_SAMPLES)"

bench-lsqb bench-analytics: compare-bench-images
	CONTAINER="$(CONTAINER)" python3 tools/bench-lsqb.py "$(IMAGE)" "$(AGE_IMAGE)" "$(NEO4J_BENCH_IMAGE)" \
		--suite "$(if $(filter bench-analytics,$@),analytics,lsqb)" \
		"$(CPUS)" "$(MEMORY)" --scale "$(LSQB_SCALE)" --warmup "$(LSQB_WARMUP)" \
		--pggql-edge-indexes "$(LSQB_PGGQL_EDGE_INDEXES)" \
		--samples "$(LSQB_SAMPLES)" --pggql-profile "$(LSQB_PGGQL_PROFILE)" \
		--pggql-fixed-leaf-count "$(LSQB_PGGQL_FIXED_LEAF_COUNT)" \
		--pggql-join-mode "$(LSQB_PGGQL_JOIN_MODE)"$(if $(LSQB_PGGQL_WORK_MEM_MB), \
		--pggql-work-mem-mb "$(LSQB_PGGQL_WORK_MEM_MB)")

bench-patterns: compare-bench-images
	CONTAINER="$(CONTAINER)" python3 tools/bench-patterns.py "$(IMAGE)" "$(AGE_IMAGE)" "$(NEO4J_BENCH_IMAGE)" \
		"$(CPUS)" "$(MEMORY)" --width "$(PATTERN_WIDTH)" \
		--warmup "$(PATTERN_WARMUP)" --samples "$(PATTERN_SAMPLES)"

bench-transactions: image compare-images
	$(CONTAINER) build --file tools/Containerfile.pg-bench --platform linux/arm64 --tag "$(TX_PGGQL_IMAGE)" \
		--build-arg "ENGINE_IMAGE=$(IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .
	$(CONTAINER) build --file tools/Containerfile.pg-bench --platform linux/arm64 --tag "$(TX_AGE_IMAGE)" \
		--build-arg "ENGINE_IMAGE=$(AGE_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .
	CONTAINER="$(CONTAINER)" python3 tools/bench-transactions.py "$(TX_PGGQL_IMAGE)" "$(TX_AGE_IMAGE)" "$(NEO4J_IMAGE)" \
		"$(CPUS)" "$(MEMORY)" --warmup "$(TX_WARMUP)" --samples "$(TX_SAMPLES)" \
		--pggql-edge-indexes "$(TX_PGGQL_EDGE_INDEXES)"

bench-shortest-rls: image
	CONTAINER="$(CONTAINER)" SHORTEST_DIRECTION="$(SHORTEST_DIRECTION)" SHORTEST_BACKGROUND="$(SHORTEST_BACKGROUND)" \
		SHORTEST_REACHABLE="$(SHORTEST_REACHABLE)" \
		sh tools/bench-shortest.sh rls "$(IMAGE)" "$(CPUS)" "$(MEMORY)" \
		"$(SHORTEST_WIDTH)" "$(SHORTEST_WARMUP)" "$(SHORTEST_SAMPLES)"

psql: image
	$(CONTAINER) run --rm --cpus "$(CPUS)" --memory "$(MEMORY)" \
		--interactive --tty "$(IMAGE)" sh tools/test-container.sh psql -X

shell: image
	$(CONTAINER) run --rm --cpus "$(CPUS)" --memory "$(MEMORY)" \
		--interactive --tty "$(IMAGE)" bash
