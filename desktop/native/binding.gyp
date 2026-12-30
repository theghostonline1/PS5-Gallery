{
  "targets": [{
    "target_name": "windows",
    "sources": ["windows.cc"],
    "defines": ["NAPI_VERSION=8", "UNICODE", "_UNICODE", "WINRT_LEAN_AND_MEAN"],
    "libraries": ["-lwindowsapp", "-lshell32", "-lole32", "-luser32"],
    "msvs_settings": {"VCCLCompilerTool": {"ExceptionHandling": 1, "AdditionalOptions": ["/std:c++20", "/permissive-", "/await:strict"]}}
  }]
}
