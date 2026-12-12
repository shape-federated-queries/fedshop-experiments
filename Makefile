# Prepare FedShop in three versions (original, specialized, publisher) on a Virtual Wall node.
# Every heavy step runs detached on the node; the laptop only starts it and fetches the results.

INVENTORY ?= inventory.yml
PLAYBOOKS := provision.yml fetch.yml fetch-results.yml progress.yml reorganize.yml reorganize-results.yml experiments.yml experiments-results.yml

# Ansible runs from this repo's uv project (pyproject.toml, uv.lock), pinned to the
# ansible-core that still manages the wall's Python 3.8 nodes.
UV_RUN := uv run --frozen

STEP ?= fetch
# The batch to derive (0 to 9), e.g. BATCH=9 for the 200 sources.
BATCH ?=
BATCH_ARG := $(if $(BATCH),-e fedshop_batch=$(BATCH))
# The (batch, version) pairs of make experiments, e.g. PAIRS="0:original"; ONLY, the queries (a dry run).
PAIRS ?=
ONLY ?=
EXPERIMENTS_ARGS := $(if $(PAIRS),-e "pairs='$(PAIRS)'") $(if $(ONLY),-e only=$(ONLY))

.PHONY: deps ping check provision fetch fetch-results progress reorganize reorganize-results experiments experiments-results experiments-official

deps:      # Install the Ansible collections this repo needs
	$(UV_RUN) ansible-galaxy collection install -r requirements.yml

ping:      # Reachability of the preparation node
	$(UV_RUN) ansible all -i $(INVENTORY) -m ping

check:     # Syntax-check every playbook
	@for pb in $(PLAYBOOKS); do $(UV_RUN) ansible-playbook -i $(INVENTORY) --syntax-check $$pb; done

provision: # Enlarge the disk (once, reboots), NAT, Node.js and Bun, the FedShop folder
	$(UV_RUN) ansible-playbook -i $(INVENTORY) provision.yml

fetch:         # Download and check FedShop200 on the node, extract its 200 sources, detached
	$(UV_RUN) ansible-playbook -i $(INVENTORY) fetch.yml

fetch-results: # Fetch the manifest of the sources and the workload into original/
	$(UV_RUN) ansible-playbook -i $(INVENTORY) fetch-results.yml

progress:      # A detached step on the node (STEP=fetch, ...): DONE, FAILED, running or not started, last log lines
	$(UV_RUN) ansible-playbook -i $(INVENTORY) -e step=$(STEP) progress.yml

reorganize:         # Derive and check the specialized and publisher versions of a batch on the node, detached
	$(UV_RUN) ansible-playbook -i $(INVENTORY) $(BATCH_ARG) reorganize.yml

reorganize-results: # Fetch the check and the manifest of a batch into batches/
	$(UV_RUN) ansible-playbook -i $(INVENTORY) $(BATCH_ARG) reorganize-results.yml

experiments:         # Set up the client and the endpoint nodes, then run the experiments on the client, detached
	$(UV_RUN) ansible-playbook -i $(INVENTORY) $(EXPERIMENTS_ARGS) experiments.yml

experiments-results: # Fetch the results of the experiments (so far) into results/experiments/, then lay them out officially
	$(UV_RUN) ansible-playbook -i $(INVENTORY) experiments-results.yml
	$(MAKE) experiments-official

# The official layout of the fetched results, as the infra repo's results/: results/<kind>/<version>/batch<k>/ for
# each kind a (batch, version) produces, and its queries in results/queries/. Copied from results/experiments/
# (the client's layout), never deleting: every benchmark run keeps its own stamp, old runs stay next to new ones.
OFFICIAL_KINDS := bench ground-truth shape-index-official shapes-official summaries
experiments-official:
	@for pair in results/experiments/*/batch*; do \
	  [ -d "$$pair/results" ] || continue; \
	  version=$$(basename $$(dirname $$pair)); batch=$$(basename $$pair); \
	  for kind in $(OFFICIAL_KINDS); do \
	    [ -d "$$pair/results/$$kind" ] || continue; \
	    mkdir -p results/$$kind/$$version/$$batch && rsync -a "$$pair/results/$$kind/" results/$$kind/$$version/$$batch/; \
	  done; \
	  if [ -d "$$pair/inputs/queries" ]; then \
	    mkdir -p results/queries/$$version/$$batch && rsync -a "$$pair/inputs/queries/" results/queries/$$version/$$batch/; \
	  fi; \
	  echo "official: $$version $$batch"; \
	done
