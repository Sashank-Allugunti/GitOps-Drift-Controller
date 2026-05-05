"""Configuration and constants for the drift controller."""

from dataclasses import dataclass, field
from typing import List, Optional

# Resource types this tool explicitly supports. Scope is narrow intentionally --
# each type has its own update semantics and error cases worth handling separately.
SUPPORTED_KINDS = {"Deployment", "Service", "ConfigMap", "Namespace"}

# Annotation key used to mark specific fields as intentionally allowed to drift.
# Example: drift.gitops.io/ignore-fields: "spec.replicas,metadata.labels.env"
IGNORE_ANNOTATION = "drift.gitops.io/ignore-fields"

# Annotation key used to exclude an entire resource from drift detection.
# Set to "true" to skip the resource.
# Example: drift.gitops.io/skip: "true"
SKIP_ANNOTATION = "drift.gitops.io/skip"

# Annotation key used to block auto-remediation for a specific resource.
# Set to "alert" to report drift without applying changes, even when --remediate is active.
# Useful for stateful resources (caches, databases) where an operator must review
# drift before it is corrected.
# Example: drift.gitops.io/remediation-policy: "alert"
REMEDIATION_POLICY_ANNOTATION = "drift.gitops.io/remediation-policy"


@dataclass
class ControllerConfig:
    manifests_dir: str
    namespace: str
    dry_run: bool = True
    remediate: bool = False
    interval: int = 60
    once: bool = False
    kubeconfig: Optional[str] = None
    output: str = "text"
    extra_ignore_fields: List[str] = field(default_factory=list)
    fail_on_drift: bool = False
