"""Pure helpers of an executable's kernel link."""

visibility(["//dart/..."])

def exec_base_dill(dep_kernels):
    """Finds the shared base dill among dependencies.

    Args:
      dep_kernels: The `DartKernelInfo` of each direct dependency.

    Returns:
      `(base_dill, base_keys, base_kmods)` of the first dependency that has one,
      else `(None, None, depset())`.
    """
    base_dill = None
    base_keys = None
    base_kmods = depset()
    for k in dep_kernels:
        kd = getattr(k, "base_dill", None)
        kk = getattr(k, "base_keys", None)
        if kd != None and kk != None:
            if base_dill == None:
                base_dill = kd
                base_keys = kk
                base_kmods = getattr(k, "base_kmods", depset())
                break
    return base_dill, base_keys, base_kmods
