IVERILOG ?= iverilog
SEEDS    ?= 1 2 3 4 5
COUNT    ?= 20000
RTL      := rtl/itch_parser.sv rtl/order_book.sv rtl/strategy_risk.sv rtl/tick_to_trade.sv

.PHONY: test synth clean
build/sim.vvp: $(RTL) tb/tb_tick_to_trade.sv
	mkdir -p build
	$(IVERILOG) -g2012 -DFORMAL_SIM -o $@ $(RTL) tb/tb_tick_to_trade.sv
build/book: cpp/book.cpp
	mkdir -p build
	$(CXX) -O3 -std=c++17 -Wall -o $@ $<

test: build/sim.vvp build/book
	set -e; for s in $(SEEDS); do for g in 0 1; do \
	  echo "== seed $$s gaps $$g"; \
	  python3 model/gen.py --seed $$s --count $(COUNT); \
	  vvp -n build/sim.vvp +gaps=$$g; \
	  diff -q build/exp_book.txt build/rtl_book.txt; \
	  diff -q build/exp_orders.txt build/rtl_orders.txt; \
	  ./build/book build/messages.bin > build/cpp_book.txt; \
	  grep '^B' build/exp_book.txt | diff -q - build/cpp_book.txt; \
	  echo PASS; \
	done; done

synth:
	cd build && vivado -mode batch -notrace -nojournal -log vivado.log -source ../scripts/impl.tcl

clean:
	rm -rf build
