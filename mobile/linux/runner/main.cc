#include "my_application.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

static bool forward_oidc_callback(int argc, char** argv) {
  for (int i = 1; i < argc; ++i) {
    if (argv[i] != nullptr && std::strncmp(argv[i], "anchor://", 9) == 0) {
      const char* tmpdir = std::getenv("TMPDIR");
      std::string dir = (tmpdir != nullptr && tmpdir[0] != '\0') ? tmpdir : "/tmp";
      if (!dir.empty() && dir.back() != '/') {
        dir.push_back('/');
      }
      std::string target = dir + "anchor_oidc_callback.url";
      std::string staging = target + ".tmp";
      FILE* f = std::fopen(staging.c_str(), "wb");
      if (f != nullptr) {
        std::fputs(argv[i], f);
        std::fclose(f);
        std::rename(staging.c_str(), target.c_str());
      }
      return true;
    }
  }
  return false;
}

int main(int argc, char** argv) {
  if (forward_oidc_callback(argc, argv)) {
    return 0;
  }
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
