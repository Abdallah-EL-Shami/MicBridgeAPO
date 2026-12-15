#include "app/application_identity.h"

#include <cassert>
#include <cstring>

int main() {
    assert(std::strcmp(micbridge::app::product_name(), "MicBridgeAPO") == 0);
    assert(std::strcmp(micbridge::app::architecture_generation(), "clean") == 0);
    return 0;
}
