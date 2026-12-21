// The solver library links and identifies itself (shown in the app's
// Solver details).

#include <doctest/doctest.h>

#include "skinsim/info.hpp"

TEST_CASE("solver library links and reports its version") {
    const std::string info = skinsim::build_info();
    CHECK(info.find("skinsim solver 0.0.1") == 0);
    CHECK(info.find("Eigen") != std::string::npos);
}
