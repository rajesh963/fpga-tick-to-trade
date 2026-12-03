// Software baseline: the same book rules as the RTL, using std::unordered_map
// and std::map. Prints book state per message and times each update.
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <map>
#include <string>
#include <unordered_map>
#include <vector>

constexpr uint32_t BASE = 1000000, NLVL = 1024;
constexpr unsigned AW = 12;

static uint64_t be(const uint8_t* p, int n) {
  uint64_t v = 0;
  for (int i = 0; i < n; ++i) v = v << 8 | p[i];
  return v;
}
static uint32_t slot(uint64_t r) { return (r ^ (r >> AW)) & ((1u << AW) - 1); }

struct Order { uint64_t ref; bool buy; uint32_t level, qty; };

struct Book {
  std::unordered_map<uint32_t, Order> orders;  // keyed by hash slot, like the RTL
  std::map<uint32_t, uint32_t> side[2];        // [ask, bid]: level -> shares
  uint32_t drops = 0;

  void insert(uint64_t ref, bool buy, uint32_t shares, uint32_t price) {
    uint32_t d = price - BASE;
    if (price < BASE || d >= NLVL * 100 || d % 100 || !shares || orders.count(slot(ref))) { ++drops; return; }
    orders[slot(ref)] = {ref, buy, d / 100, shares};
    side[buy][d / 100] += shares;
  }
  int reduce(uint64_t ref, uint32_t shares, bool all) {
    auto it = orders.find(slot(ref));
    if (it == orders.end() || it->second.ref != ref) { ++drops; return -1; }
    Order& o = it->second;
    uint32_t dec = all ? o.qty : std::min(shares, o.qty);
    bool buy = o.buy;
    auto lv = side[buy].find(o.level);
    if ((lv->second -= dec) == 0) side[buy].erase(lv);
    if ((o.qty -= dec) == 0) orders.erase(it);
    return buy;
  }
  bool apply(const uint8_t* m) {
    if (be(m + 1, 2) != 1) return false;
    uint64_t ref = be(m + 11, 8);
    switch (m[0]) {
      case 'A': case 'F': insert(ref, m[19] == 'B', be(m + 20, 4), be(m + 32, 4)); break;
      case 'E': case 'C': case 'X': reduce(ref, be(m + 19, 4), false); break;
      case 'D': reduce(ref, 0, true); break;
      case 'U': { int s = reduce(ref, 0, true); if (s >= 0) insert(be(m + 19, 8), s, be(m + 27, 4), be(m + 31, 4)); break; }
      default: return false;
    }
    return true;
  }
};

int main(int argc, char** argv) {
  std::ifstream in(argc > 1 ? argv[1] : "build/messages.bin", std::ios::binary);
  std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), {});
  if (data.empty()) { std::fprintf(stderr, "no input\n"); return 1; }
  Book book;
  std::vector<long> ns;
  for (size_t i = 0; i + 2 <= data.size();) {
    size_t len = be(&data[i], 2);
    const uint8_t* m = &data[i + 2];
    i += 2 + len;
    auto t0 = std::chrono::steady_clock::now();
    bool used = book.apply(m);
    int bi = -1, ai = -1; uint32_t bq = 0, aq = 0;
    if (!book.side[1].empty()) { bi = book.side[1].rbegin()->first; bq = book.side[1].rbegin()->second; }
    if (!book.side[0].empty()) { ai = book.side[0].begin()->first; aq = book.side[0].begin()->second; }
    auto t1 = std::chrono::steady_clock::now();
    if (!used) continue;
    ns.push_back(std::chrono::duration_cast<std::chrono::nanoseconds>(t1 - t0).count());
    std::printf("B %d %u %d %u\n", bi, bq, ai, aq);
  }
  if (ns.empty()) return 1;
  std::sort(ns.begin(), ns.end());
  auto pct = [&](double p) { return ns[size_t(p * (ns.size() - 1))]; };
  std::fprintf(stderr, "C++ book update (ns, incl. timer): p50 %ld p99 %ld p99.9 %ld max %ld, n=%zu\n",
               pct(.5), pct(.99), pct(.999), ns.back(), ns.size());
}
