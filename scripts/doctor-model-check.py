#!/usr/bin/env python3
"""
OpenCode model configuration doctor.

Validates capability flags, referential integrity, API key presence,
output cap, and zombie config. Reads opencode.json and
oh-my-opencode-slim.json (core config + slim plugin config).

Usage:
    python3 doctor-model-check.py
    python3 doctor-model-check.py --core-config /path/to/opencode.json
    python3 doctor-model-check.py --quiet    # exit code only, no output

Exit codes:
    0 = all clear (includes warnings-only — they don't block)
    1 = critical errors found
"""

import json
import os
import re
import sys
import argparse
import contextlib
import copy
import importlib.util
import io
import shutil
import subprocess
import tempfile
from pathlib import Path

# ── ansi ────────────────────────────────────────────────────────────────
GREEN  = "\033[0;32m"
RED    = "\033[0;31m"
YELLOW = "\033[0;33m"
DIM    = "\033[2m"
BOLD   = "\033[1m"
RESET  = "\033[0m"

# ── helpers ─────────────────────────────────────────────────────────────

def load_json(path_str: str) -> dict:
    """Load JSON, expanding ~ and raising clean errors."""
    p = Path(path_str).expanduser()
    if not p.exists():
        raise FileNotFoundError(f"Config file not found: {p}")
    with open(p) as f:
        return json.load(f)


MAGENTA = "\033[0;35m"

def check(severity: str, label: str, predicate: bool, detail: str = "",
          errors: int = 0, warnings: int = 0) -> tuple[int, int]:
    """Print a single check result and bump the appropriate counter.

    CRITICAL → ✗ red, bumps errors (exit 1 on fail)
    HIGH     → ✗ magenta, bumps warnings (non-blocking)
    WARNING  → ⚠ yellow, bumps warnings (non-blocking)
    """
    if predicate:
        return errors, warnings
    if severity == "CRITICAL":
        print(f"  {RED}✗{RESET} [{severity}] {label}  {DIM}{detail}{RESET}")
        return errors + 1, warnings
    elif severity == "HIGH":
        print(f"  {MAGENTA}✗{RESET} [{severity}] {label}  {DIM}{detail}{RESET}")
        return errors, warnings + 1
    else:  # WARNING
        print(f"  {YELLOW}⚠{RESET} [{severity}] {label}  {DIM}{detail}{RESET}")
        return errors, warnings + 1


def iter_models(pv: dict) -> list[tuple[str, dict]]:
    """Safely iterate model entries from a provider dict.

    Guards against None, list, or missing 'models' key.
    """
    models = pv.get("models")
    if not isinstance(models, dict):
        return []
    return list(models.items())


def normalize_model_ref(
    value, path: str = "model", *, allow_object: bool = False
) -> tuple[list[str], list[tuple[str, str]]]:
    """Normalize model references and return precise validation errors."""
    if isinstance(value, str):
        if value.strip():
            return [value], []
        return [], [(path, "expected a non-empty model ID string")]

    if isinstance(value, dict):
        if not allow_object:
            return [], [(path, "expected a model string or non-empty array")]
        refs = []
        issues = []
        model_id = value.get("id")
        if isinstance(model_id, str) and model_id.strip():
            refs.append(model_id)
        else:
            issues.append((f"{path}.id", "expected a non-empty string"))
        if "variant" in value and not isinstance(value["variant"], str):
            issues.append((f"{path}.variant", "expected a string"))
        return refs, issues

    if isinstance(value, list):
        if allow_object:
            return [], [(path, "nested model arrays are not supported")]
        if not value:
            return [], [(path, "expected a non-empty model array")]
        refs = []
        issues = []
        for index, item in enumerate(value):
            item_refs, item_issues = normalize_model_ref(
                item, f"{path}[{index}]", allow_object=True
            )
            refs.extend(item_refs)
            issues.extend(item_issues)
        return refs, issues

    return [], [(
        path,
        f"expected a model string, object, or non-empty array; got {type(value).__name__}",
    )]

def check_temperature(core: dict) -> tuple[int, int]:
    """C1: temperature flag present on every custom-provider (npm) model.

    `temperature: true`  → exposed to the model (pass)
    `temperature: false` → intentional suppression (pass; e.g. Kimi K3)
    missing / None       → CRITICAL (plugin temperatures silently dropped)
    """
    errors = warnings = 0
    for pn, pv in core.get("provider", {}).items():
        if "npm" not in pv:
            continue
        for mn, mv in iter_models(pv):
            errors, warnings = check(
                "CRITICAL",
                f"Missing temperature flag on {pn}/{mn}",
                mv.get("temperature") is not None,
                "plugin temperatures silently dropped "
                "(set true, or false if intentionally suppressed)",
                errors, warnings,
            )
    return errors, warnings


def check_reasoning(core: dict) -> tuple[int, int]:
    """C2: reasoning:true on reasoning-capable custom-provider models."""
    errors = warnings = 0
    patterns = {"glm", "deepseek", "kimi", "gemini-3", "nemotron", "qwen3", "claude"}
    for pn, pv in core.get("provider", {}).items():
        if "npm" not in pv:
            continue
        for mn, mv in iter_models(pv):
            if any(p in mn.lower() for p in patterns):
                errors, warnings = check(
                    "WARNING",
                    f"Missing reasoning:true on {pn}/{mn}",
                    bool(mv.get("reasoning")),
                    "reasoning capability not exposed",
                    errors, warnings,
                )
    return errors, warnings


QWEN_MODEL_REF = "alibaba-token-plan/qwen3.8-max-preview"
GLM_ALIBABA_MODEL_REF = "alibaba-token-plan/glm-5.2"
BUILTIN_MODEL_REFS = {QWEN_MODEL_REF, GLM_ALIBABA_MODEL_REF}


def presets_section(slim: dict) -> tuple[dict, int, int]:
    """Normalize the top-level presets section for all consumers.

    Returns (presets_dict, errors, warnings). A missing key yields {} so the
    ten-preset assertions report the absence; a present-but-malformed value
    (null, list, string, …) yields one clean CRITICAL instead of a traceback.
    """
    errors = warnings = 0
    if not isinstance(slim, dict) or "presets" not in slim:
        return {}, errors, warnings
    raw = slim["presets"]
    if isinstance(raw, dict):
        return raw, errors, warnings
    errors, warnings = check(
        "CRITICAL",
        "malformed presets section",
        False,
        f"expected an object of preset entries; got {type(raw).__name__}",
        errors, warnings,
    )
    return {}, errors, warnings


def collect_valid_models(core: dict) -> set[str]:
    """Build set of 'providerId/modelId' strings from opencode.json."""
    valid = set(BUILTIN_MODEL_REFS)
    for pn, pv in core.get("provider", {}).items():
        for mn, _mv in iter_models(pv):
            valid.add(f"{pn}/{mn}")
    return valid


def check_referential_integrity(core: dict, slim: dict) -> tuple[int, int]:
    """C3: every model reference in slim.json resolves to a defined model.

    Model references may be a string or a non-empty flat array containing
    strings and {id, variant?} objects. Every element must be valid and resolve.

    Note: `fallback.chains` was removed in v2.0.4. Fallback ordering is
    now expressed by the array order on each agent's `model` field.
    """
    errors = warnings = 0
    valid = collect_valid_models(core)
    agent_presets, e, w = presets_section(slim)
    errors += e
    warnings += w

    # council presets
    for preset_name, preset in slim.get("council", {}).get("presets", {}).items():
        for role, entry in preset.items():
            model_path = f"council.{preset_name}.{role}.model"
            refs, issues = normalize_model_ref(
                entry.get("model") if isinstance(entry, dict) else None,
                model_path,
            )
            for path, detail in issues:
                errors, warnings = check(
                    "CRITICAL",
                    f"Malformed model reference: {path}",
                    False,
                    detail,
                    errors, warnings,
                )
            for mid in refs:
                errors, warnings = check(
                    "CRITICAL",
                    f"Broken reference: council.{preset_name}.{role} → {mid}",
                    mid in valid,
                    "model not defined in opencode.json",
                    errors, warnings,
                )

    # agent presets (model may be a string or array of fallback models)
    for preset_name, preset in agent_presets.items():
        for agent_name, agent_cfg in preset.items():
            model_path = f"preset.{preset_name}.{agent_name}.model"
            refs, issues = normalize_model_ref(
                agent_cfg.get("model") if isinstance(agent_cfg, dict) else None,
                model_path,
            )
            for path, detail in issues:
                errors, warnings = check(
                    "CRITICAL",
                    f"Malformed model reference: {path}",
                    False,
                    detail,
                    errors, warnings,
                )
            for mid in refs:
                errors, warnings = check(
                    "CRITICAL",
                    f"Broken reference: preset.{preset_name}.{agent_name} → {mid}",
                    mid in valid,
                    "model not defined in opencode.json",
                    errors, warnings,
                )

    return errors, warnings


OPENAI_FAST_REFERENCE_EQUIVALENCE = {
    "openai/gpt-5.6-sol-fast": "openai/gpt-5.6-sol",
    "openai/gpt-5.6-terra-fast": "openai/gpt-5.6-terra",
    "openai/gpt-5.6-luna-fast": "openai/gpt-5.6-luna",
    "openai/gpt-5.5-fast": "openai/gpt-5.5",
}

OPENAI_FAST_SPEC = {
    "gpt-5.6-sol-fast": {
        "base": "gpt-5.6-sol",
        "fields": (
            (("id",), "gpt-5.6-sol", "canonical id"),
            (("name",), "GPT-5.6 Sol Fast (ChatGPT OAuth)", "name"),
            (("limit", "context"), 500000, "context limit"),
            (("limit", "input"), 372000, "input limit"),
            (("limit", "output"), 128000, "output limit"),
            (("options", "reasoningEffort"), "xhigh", "xhigh effort"),
            (("options", "serviceTier"), "priority", "Priority tier"),
            (("variants", "max", "reasoningEffort"), "max", "max variant"),
        ),
    },
    "gpt-5.6-terra-fast": {
        "base": "gpt-5.6-terra",
        "fields": (
            (("id",), "gpt-5.6-terra", "canonical id"),
            (("name",), "GPT-5.6 Terra Fast (ChatGPT OAuth)", "name"),
            (("limit", "context"), 500000, "context limit"),
            (("limit", "input"), 372000, "input limit"),
            (("limit", "output"), 128000, "output limit"),
            (("options", "reasoningEffort"), "xhigh", "xhigh effort"),
            (("options", "serviceTier"), "priority", "Priority tier"),
            (("variants", "max", "reasoningEffort"), "max", "max variant"),
        ),
    },
    "gpt-5.6-luna-fast": {
        "base": "gpt-5.6-luna",
        "fields": (
            (("id",), "gpt-5.6-luna", "canonical id"),
            (("name",), "GPT-5.6 Luna Fast (ChatGPT OAuth)", "name"),
            (("limit", "context"), 500000, "context limit"),
            (("limit", "input"), 372000, "input limit"),
            (("limit", "output"), 128000, "output limit"),
            (("options", "reasoningEffort"), "xhigh", "xhigh effort"),
            (("options", "serviceTier"), "priority", "Priority tier"),
            (("variants", "max", "reasoningEffort"), "max", "max variant"),
        ),
    },
    "gpt-5.5-fast": {
        "base": "gpt-5.5",
        "fields": (
            (("id",), "gpt-5.5", "canonical id"),
            (("name",), "GPT-5.5 Fast (ChatGPT OAuth)", "name"),
            (("limit", "context"), 400000, "context limit"),
            (("limit", "input"), 272000, "input limit"),
            (("limit", "output"), 128000, "output limit"),
            (("options", "serviceTier"), "priority", "Priority tier"),
        ),
    },
}

EXPECTED_PRESETS = {
    "custom", "balanced", "premium", "deepseek", "cheap", "openai",
    "openai-fast", "kimi", "qwen", "glm-alibaba",
}
EXPECTED_CORE_MODEL_COUNT = 21
EXPECTED_CUSTOM_PROVIDER_COUNT = 4
EXPECTED_NPM_PROVIDER_MODEL_COUNT = 10
OMO_VERSION = "2.2.11"
PREVIOUS_OMO_VERSION = "2.2.8"
OMO_PIN = f"oh-my-opencode-slim@{OMO_VERSION}"
OMO_SCHEMA = (
    f"https://unpkg.com/oh-my-opencode-slim@{OMO_VERSION}/"
    "oh-my-opencode-slim.schema.json"
)
# Root OpenCode plugin/SDK graph and the intentionally different nested
# plugin/SDK versions resolved inside the OMO package. Never assert that
# root equals nested — they are separate contracts.
EXPECTED_ROOT_OPENCODE_VERSION = "1.18.16"
EXPECTED_NESTED_OPENCODE_VERSION = "1.18.13"
OPENCODE_PACKAGES = ("@opencode-ai/plugin", "@opencode-ai/sdk")
EXPECTED_FALLBACK = {"enabled": True, "maxRetries": 3}
LEGACY_FALLBACK_KEYS = {"timeoutMs", "retryDelayMs", "retry_on_empty", "runtimeOverride"}
EXPECTED_BACKGROUND_JOBS = {
    "maxSessionsPerAgent": 2,
    "readContextMinLines": 10,
    "readContextMaxFiles": 8,
}
# Built-in websearch role matrix replacing the removed plugin websearch MCP.
WEBSEARCH_PERMISSION_MATRIX = {
    "orchestrator": "allow",
    "oracle": "allow",
    "designer": "allow",
    "librarian": "allow",
    "explorer": "deny",
    "fixer": "deny",
    "observer": "deny",
}
REMOVED_TOP_LEVEL_KEYS = {"tmux", "interview", "websearch"}
REMOVED_COUNCIL_KEYS = {
    "councillor_execution_mode",
    "timeout",
    "councillor_retries",
    "master",
}
KIMI_MODEL_REF = "kimi-for-coding/kimi-k3-1m"
SOL_FAST_HIGH_MODEL_REF = "openai/gpt-5.6-sol-fast-high"
KIMI_MODEL_SPEC = {
    "id": "k3",
    "name": "Kimi K3 1M (Kimi Coding API)",
    "reasoning": True,
    "temperature": False,
    "limit": {"context": 1048576, "output": 131072},
    "modalities": {"input": ["text", "image"], "output": ["text"]},
    "attachment": True,
    "options": {"effort": "max"},
    "variants": {
        "high": {"disabled": True},
        "max": {"disabled": True},
    },
}
OPENROUTER_KIMI_MODEL_SPEC = {
    "name": "Kimi K3 (via OpenRouter)",
    "reasoning": True,
    "temperature": False,
    "limit": {"context": 1048576, "output": 131072},
    "modalities": {"input": ["text", "image"], "output": ["text"]},
    "attachment": True,
}
SOL_FAST_HIGH_MODEL_SPEC = {
    "id": "gpt-5.6-sol",
    "name": "GPT-5.6 Sol Fast High (ChatGPT OAuth)",
    "limit": {"context": 500000, "input": 372000, "output": 128000},
    "options": {"reasoningEffort": "high", "serviceTier": "priority"},
    "variants": {"max": {"disabled": True}},
}
KIMI_COUNCIL_SPEC = {
    "reviewer-1": {"model": KIMI_MODEL_REF},
    "reviewer-2": {"model": "openai/gpt-5.5-fast", "variant": "xhigh"},
    "reviewer-3": {
        "model": "deepseek/deepseek-v4-pro",
        "variant": "max",
    },
}
QWEN_COUNCIL_SPEC = {
    "reviewer-1": {"model": QWEN_MODEL_REF, "variant": "xhigh"},
    "reviewer-2": {"model": "openai/gpt-5.5-fast", "variant": "xhigh"},
    "reviewer-3": {
        "model": "deepseek/deepseek-v4-pro",
        "variant": "max",
    },
}
GLM_ALIBABA_COUNCIL_SPEC = {
    "reviewer-1": {"model": GLM_ALIBABA_MODEL_REF, "variant": "max"},
    "reviewer-2": {"model": "openai/gpt-5.6-sol", "variant": "xhigh"},
    "reviewer-3": {"model": "openrouter/anthropic/claude-sonnet-4.6"},
}


def check_omo_contract(
    core: dict,
    slim: dict,
    tui: dict | None = None,
) -> tuple[int, int]:
    """Validate the exact omo-slim pin/schema and v2.2.11 config surface."""
    errors = warnings = 0

    def require(label: str, predicate: bool, detail: str) -> None:
        nonlocal errors, warnings
        errors, warnings = check(
            "CRITICAL", label, predicate, detail, errors, warnings
        )

    def omo_plugins(config: dict) -> list[str]:
        plugins = config.get("plugin", []) if isinstance(config, dict) else []
        if not isinstance(plugins, list):
            return []
        return [
            entry
            for entry in plugins
            if isinstance(entry, str)
            and entry.split("@", 1)[0] == "oh-my-opencode-slim"
        ]

    require(
        "exact omo-slim core pin",
        omo_plugins(core) == [OMO_PIN],
        f"expected exactly {OMO_PIN!r}",
    )
    if tui is not None:
        require(
            "exact omo-slim TUI pin",
            omo_plugins(tui) == [OMO_PIN],
            f"expected exactly {OMO_PIN!r}",
        )
    require(
        "exact omo-slim schema",
        slim.get("$schema") == OMO_SCHEMA,
        f"expected {OMO_SCHEMA!r}",
    )

    removed_top_level = sorted(REMOVED_TOP_LEVEL_KEYS.intersection(slim))
    require(
        "no removed omo-slim top-level keys (tmux/interview/websearch)",
        not removed_top_level,
        f"removed keys present: {removed_top_level}",
    )
    require(
        "optional webfetch block omitted (upstream defaults apply)",
        "webfetch" not in slim,
        "omit webfetch; the enhanced webfetch stays enabled by default",
    )

    fallback = slim.get("fallback", {})
    require(
        "exact fallback key set and values (enabled+maxRetries)",
        fallback == EXPECTED_FALLBACK,
        f"expected exactly {EXPECTED_FALLBACK}; got {fallback!r}",
    )
    legacy_fallback = sorted(
        LEGACY_FALLBACK_KEYS.intersection(fallback)
        if isinstance(fallback, dict) else []
    )
    require(
        "no legacy fallback keys removed in omo-slim 2.2.11",
        not legacy_fallback,
        "2.2.11 silently strips these before strict parsing; their presence "
        f"must still be rejected: {legacy_fallback}",
    )

    council = slim.get("council", {})
    removed = sorted(
        REMOVED_COUNCIL_KEYS.intersection(council)
        if isinstance(council, dict) else REMOVED_COUNCIL_KEYS
    )
    require(
        "no removed omo-slim council keys",
        not removed,
        f"removed keys present: {removed}",
    )
    background_jobs = slim.get("backgroundJobs", {})
    require(
        "exact backgroundJobs configured values (2/10/8)",
        background_jobs == EXPECTED_BACKGROUND_JOBS,
        "preserve the configured maxSessionsPerAgent/readContext values; "
        f"got {background_jobs!r}",
    )
    require(
        "backgroundJobs.strategy omitted (schema default latest)",
        isinstance(background_jobs, dict) and "strategy" not in background_jobs,
        "omit strategy; do not adopt checkpoint-compatible without cache telemetry",
    )
    require(
        "backgroundJobs.maxRetainedSnapshots omitted (schema default 20)",
        isinstance(background_jobs, dict)
        and "maxRetainedSnapshots" not in background_jobs,
        "omit maxRetainedSnapshots; the upstream default already retains 20 "
        "snapshots per checkpoint cache epoch",
    )
    require(
        "backgroundJobs.continueOnIdle omitted (schema default false)",
        isinstance(background_jobs, dict) and "continueOnIdle" not in background_jobs,
        "omit continueOnIdle to keep idle continuation disabled",
    )
    new_background_fields = sorted(
        {"maxContextLines", "wallClockTimeoutMs", "abortGraceMs"}
        .intersection(background_jobs)
        if isinstance(background_jobs, dict) else []
    )
    require(
        "backgroundJobs 2.2.11 optional fields omitted (upstream defaults)",
        not new_background_fields,
        "omit maxContextLines/wallClockTimeoutMs/abortGraceMs so upstream "
        f"defaults (50000/0/10000) apply; got {new_background_fields}",
    )

    presets, e, w = presets_section(slim)
    errors += e
    warnings += w
    mcp_offenders = [
        f"{preset_name}.{agent_name}"
        for preset_name, preset in presets.items()
        if isinstance(preset, dict)
        for agent_name, entry in preset.items()
        if isinstance(entry, dict)
        and isinstance(entry.get("mcps"), list)
        and "websearch" in entry["mcps"]
    ]
    require(
        "no plugin websearch MCP in any agent mcps array",
        not mcp_offenders,
        "omo-slim 2.2.11 removed the plugin websearch MCP; offenders: "
        f"{mcp_offenders}",
    )
    for preset_name, preset in presets.items():
        if not isinstance(preset, dict):
            continue
        for role, expected_action in WEBSEARCH_PERMISSION_MATRIX.items():
            entry = preset.get(role, {})
            require(
                f"permission.websearch={expected_action}: {preset_name}.{role}",
                isinstance(entry, dict)
                and entry.get("permission") == {"websearch": expected_action},
                "exact built-in websearch matrix preserves the removed "
                "plugin-MCP role capabilities",
            )
        for role, entry in preset.items():
            if role in WEBSEARCH_PERMISSION_MATRIX or not isinstance(entry, dict):
                continue
            require(
                f"no search permission override: {preset_name}.{role}",
                "permission" not in entry,
                "council/councillor roles need no override; omo-slim 2.2.11 "
                "applies a later wildcard deny removing search from their tools",
            )
    return errors, warnings


def check_kimi_profile(
    core: dict,
    slim: dict,
    *,
    expected_default: str | None = None,
) -> tuple[int, int]:
    """Validate the exact K3 preset, intrinsic effort, and fallback alias contract."""
    errors = warnings = 0

    def require(label: str, predicate: bool, detail: str) -> None:
        nonlocal errors, warnings
        errors, warnings = check(
            "CRITICAL", label, predicate, detail, errors, warnings
        )

    def first_model(entry: dict) -> str | None:
        value = entry.get("model") if isinstance(entry, dict) else None
        if isinstance(value, list) and value:
            first = value[0]
            return first.get("id") if isinstance(first, dict) else first
        return value if isinstance(value, str) else None

    def collect_string_paths(value, path: str = "") -> list[tuple[str, str]]:
        found = []
        if isinstance(value, str):
            found.append((path, value))
        elif isinstance(value, list):
            for index, item in enumerate(value):
                found.extend(collect_string_paths(item, f"{path}[{index}]"))
        elif isinstance(value, dict):
            for key, item in value.items():
                child = f"{path}.{key}" if path else key
                found.append((f"{child}#key", str(key)))
                found.extend(collect_string_paths(item, child))
        return found

    presets, e, w = presets_section(slim)
    errors += e
    warnings += w
    council_presets = slim.get("council", {}).get("presets", {})
    require(
        "exact ten agent presets",
        isinstance(presets, dict) and set(presets) == EXPECTED_PRESETS,
        f"expected {sorted(EXPECTED_PRESETS)}",
    )
    require(
        "exact ten council presets",
        isinstance(council_presets, dict)
        and set(council_presets) == EXPECTED_PRESETS,
        f"expected {sorted(EXPECTED_PRESETS)}",
    )

    kimi_models = (
        core.get("provider", {}).get("kimi-for-coding", {}).get("models", {})
    )
    require(
        "sole direct Kimi model is K3 1M",
        isinstance(kimi_models, dict) and set(kimi_models) == {"kimi-k3-1m"},
        "expected only kimi-for-coding/kimi-k3-1m",
    )
    require(
        "exact intrinsic-max K3 model config",
        isinstance(kimi_models, dict)
        and kimi_models.get("kimi-k3-1m") == KIMI_MODEL_SPEC,
        "local K3 alias must map to canonical wire ID k3, suppress temperature, "
        "retain declared 1M/128K metadata expected for entitled plans, use base "
        "effort max, and disable high/max variants; no successful request above "
        "262K has been locally proven",
    )

    openai_models = core.get("provider", {}).get("openai", {}).get("models", {})
    require(
        "exact Sol Fast-high alias config",
        isinstance(openai_models, dict)
        and openai_models.get("gpt-5.6-sol-fast-high")
        == SOL_FAST_HIGH_MODEL_SPEC,
        "alias must map to gpt-5.6-sol with base high effort, Priority tier, "
        "and disabled max",
    )
    unexpected_sol_high_aliases = [
        model_id
        for model_id, model in openai_models.items()
        if isinstance(model, dict)
        and model_id != "gpt-5.6-sol-fast-high"
        and model.get("id") == "gpt-5.6-sol"
        and model.get("options", {}).get("reasoningEffort") == "high"
    ] if isinstance(openai_models, dict) else []
    require(
        "orphaned non-fast Sol-high alias removed",
        not unexpected_sol_high_aliases,
        f"unexpected high-effort Sol aliases: {unexpected_sol_high_aliases}",
    )
    openrouter_models = (
        core.get("provider", {}).get("openrouter", {}).get("models", {})
    )
    require(
        "exact OpenRouter K3 fallback model config",
        isinstance(openrouter_models, dict)
        and openrouter_models.get("moonshotai/kimi-k3")
        == OPENROUTER_KIMI_MODEL_SPEC,
        "OpenRouter K3 must use the configured name, capabilities, 1M/128K "
        "limits, text+image input, text output, and attachments",
    )

    kimi = presets.get("kimi", {}) if isinstance(presets, dict) else {}
    expected_roles = {
        "orchestrator": (KIMI_MODEL_REF, None, None),
        "oracle": ("openai/gpt-5.5-fast", "xhigh", 0.2),
        "librarian": ("openai/gpt-5.6-sol-fast", "high", 0.2),
        "explorer": ("openai/gpt-5.6-sol-fast", "high", 0.1),
        "fixer": ("openai/gpt-5.6-sol-fast", "high", 0.2),
        "designer": ("openai/gpt-5.6-sol-fast", "high", 0.4),
        "observer": ("openai/gpt-5.6-sol-fast", "high", 0.2),
        "council": ("openai/gpt-5.6-sol-fast", "high", 0.2),
    }
    require(
        "exact Kimi preset roles",
        isinstance(kimi, dict) and set(kimi) == set(expected_roles),
        f"expected roles {sorted(expected_roles)}",
    )
    for role, (expected_model, expected_variant, expected_temperature) in expected_roles.items():
        entry = kimi.get(role, {}) if isinstance(kimi, dict) else {}
        require(
            f"Kimi {role} primary model",
            first_model(entry) == expected_model,
            f"expected {expected_model}",
        )
        if expected_variant is None:
            require(
                f"Kimi {role} has no top-level variant",
                "variant" not in entry,
                "intrinsic K3 effort must not be overridden",
            )
        else:
            require(
                f"Kimi {role} variant",
                entry.get("variant") == expected_variant,
                f"expected {expected_variant}",
            )
        if expected_temperature is None:
            require(
                f"Kimi {role} has no temperature",
                "temperature" not in entry,
                "K3 suppresses temperature",
            )
        else:
            require(
                f"Kimi {role} temperature",
                entry.get("temperature") == expected_temperature,
                f"expected {expected_temperature}",
            )

    for preset_name, roles in presets.items() if isinstance(presets, dict) else ():
        if not isinstance(roles, dict):
            continue
        for role, entry in roles.items():
            if first_model(entry) != KIMI_MODEL_REF:
                continue
            require(
                f"Direct K3 primary has no top-level variant: {preset_name}.{role}",
                "variant" not in entry,
                "intrinsic K3 effort must not be overridden",
            )
            require(
                f"Direct K3 primary has no temperature: {preset_name}.{role}",
                "temperature" not in entry,
                "K3 suppresses temperature",
            )

    allowed_alias_paths = {
        "presets.kimi.orchestrator.model[1]",
        "presets.qwen.orchestrator.model[1]",
    }
    alias_paths = {
        path
        for path, value in collect_string_paths(slim)
        if value == SOL_FAST_HIGH_MODEL_REF
    }
    require(
        "Sol Fast-high alias restricted to Kimi-derived first fallbacks",
        alias_paths == allowed_alias_paths,
        f"expected alias only at {sorted(allowed_alias_paths)}; got {sorted(alias_paths)}",
    )
    orchestrator_models = (
        kimi.get("orchestrator", {}).get("model") if isinstance(kimi, dict) else None
    )
    require(
        "Kimi orchestrator first fallback is Sol Fast-high alias",
        isinstance(orchestrator_models, list)
        and len(orchestrator_models) > 1
        and orchestrator_models[1] == SOL_FAST_HIGH_MODEL_REF,
        f"expected {SOL_FAST_HIGH_MODEL_REF} at model[1]",
    )
    expected_fixer_chain = [
        "openai/gpt-5.6-sol-fast",
        KIMI_MODEL_REF,
        "deepseek/deepseek-v4-pro",
        "openrouter/deepseek/deepseek-v4-pro",
        "openrouter/qwen/qwen3-coder:free",
    ]
    fixer_models = kimi.get("fixer", {}).get("model") if isinstance(kimi, dict) else None
    require(
        "exact Kimi fixer fallback chain",
        fixer_models == expected_fixer_chain,
        f"expected {expected_fixer_chain}",
    )

    require(
        "exact Kimi council composition",
        council_presets.get("kimi") == KIMI_COUNCIL_SPEC
        if isinstance(council_presets, dict) else False,
        "expected K3 intrinsic max, GPT-5.5 Fast xhigh, and DeepSeek V4 Pro max",
    )

    kimi_gpt_refs = [
        (path, value)
        for path, value in collect_string_paths({
            "preset": kimi,
            "council": council_presets.get("kimi", {})
            if isinstance(council_presets, dict) else {},
        })
        if value.startswith("openai/gpt-") and "-fast" not in value
    ]
    require(
        "all Kimi GPT routes use Fast/Priority models",
        not kimi_gpt_refs,
        f"non-fast GPT references: {kimi_gpt_refs}",
    )

    active_strings = collect_string_paths(core) + collect_string_paths(slim)
    stale = sorted({
        value
        for _path, value in active_strings
        if "k2.7" in value.lower()
        or "kimi-k2" in value.lower()
        or value == "kimi-for-coding/kimi-for-coding"
        or value == "k3[1m]"
    })
    require(
        "no stale Kimi API IDs",
        not stale,
        f"stale active values: {stale}",
    )

    if expected_default is not None:
        require(
            "expected Kimi-migration default preset",
            slim.get("preset") == expected_default
            and slim.get("council", {}).get("default_preset") == expected_default,
            f"expected top-level and council default {expected_default!r}",
        )

    return errors, warnings


def check_qwen_profile(
    core: dict,
    slim: dict,
    *,
    expected_default: str | None = None,
) -> tuple[int, int]:
    """Validate the built-in Qwen preset and its structural Kimi parity."""
    errors = warnings = 0

    def require(label: str, predicate: bool, detail: str) -> None:
        nonlocal errors, warnings
        errors, warnings = check(
            "CRITICAL", label, predicate, detail, errors, warnings
        )

    def first_model(entry: dict) -> str | None:
        value = entry.get("model") if isinstance(entry, dict) else None
        if isinstance(value, list) and value:
            first = value[0]
            return first.get("id") if isinstance(first, dict) else first
        return value if isinstance(value, str) else None

    def collect_string_paths(value, path: str = "") -> list[tuple[str, str]]:
        found = []
        if isinstance(value, str):
            found.append((path, value))
        elif isinstance(value, list):
            for index, item in enumerate(value):
                found.extend(collect_string_paths(item, f"{path}[{index}]"))
        elif isinstance(value, dict):
            for key, item in value.items():
                child = f"{path}.{key}" if path else key
                found.extend(collect_string_paths(item, child))
        return found

    providers = core.get("provider", {})
    total_models = sum(
        len(provider.get("models", {}))
        for provider in providers.values()
        if isinstance(provider, dict) and isinstance(provider.get("models"), dict)
    ) if isinstance(providers, dict) else 0
    custom_provider_count = sum(
        1 for provider in providers.values()
        if isinstance(provider, dict) and "npm" in provider
    ) if isinstance(providers, dict) else 0
    npm_provider_model_count = sum(
        len(provider.get("models", {}))
        for provider in providers.values()
        if isinstance(provider, dict) and "npm" in provider
        and isinstance(provider.get("models"), dict)
    ) if isinstance(providers, dict) else 0
    require(
        "exact public core model count",
        total_models == EXPECTED_CORE_MODEL_COUNT,
        f"expected {EXPECTED_CORE_MODEL_COUNT} explicit models; got {total_models}",
    )
    require(
        "exact custom npm-provider count",
        custom_provider_count == EXPECTED_CUSTOM_PROVIDER_COUNT,
        f"expected {EXPECTED_CUSTOM_PROVIDER_COUNT} custom npm providers; "
        f"got {custom_provider_count}",
    )
    require(
        "exact explicit npm-provider model count",
        npm_provider_model_count == EXPECTED_NPM_PROVIDER_MODEL_COUNT,
        f"expected {EXPECTED_NPM_PROVIDER_MODEL_COUNT} explicit models across "
        f"npm providers; got {npm_provider_model_count}",
    )
    require(
        "built-in Qwen adds no explicit core provider",
        isinstance(providers, dict) and "alibaba-token-plan" not in providers,
        "models.opencode.ai (the OpenCode 1.18.16 catalog) supplies the "
        "adapter, base URL, limits, and modalities; "
        "/connect writes provider-keyed credentials to "
        "~/.local/share/opencode/auth.json; one minimal live empty-directory "
        "--pure xhigh canary proved stored auth, built-in routing, exact preview "
        "ID acceptance, and response QWEN_CANARY_OK, but not long context, "
        "vision/video, tools, or large reasoning consumption",
    )

    presets, e, w = presets_section(slim)
    errors += e
    warnings += w
    council_presets = slim.get("council", {}).get("presets", {})
    require(
        "exact ten agent presets for Qwen",
        isinstance(presets, dict) and set(presets) == EXPECTED_PRESETS,
        f"expected {sorted(EXPECTED_PRESETS)}",
    )
    require(
        "exact ten council presets for Qwen",
        isinstance(council_presets, dict)
        and set(council_presets) == EXPECTED_PRESETS,
        f"expected {sorted(EXPECTED_PRESETS)}",
    )

    qwen = presets.get("qwen", {}) if isinstance(presets, dict) else {}
    expected_roles = {
        "orchestrator": (QWEN_MODEL_REF, "xhigh", None),
        "oracle": ("openai/gpt-5.5-fast", "xhigh", 0.2),
        "librarian": ("openai/gpt-5.6-sol-fast", "high", 0.2),
        "explorer": ("openai/gpt-5.6-sol-fast", "high", 0.1),
        "fixer": ("openai/gpt-5.6-sol-fast", "high", 0.2),
        "designer": ("openai/gpt-5.6-sol-fast", "high", 0.4),
        "observer": ("openai/gpt-5.6-sol-fast", "high", 0.2),
        "council": ("openai/gpt-5.6-sol-fast", "high", 0.2),
    }
    require(
        "exact public Qwen preset roles",
        isinstance(qwen, dict) and set(qwen) == set(expected_roles),
        f"expected roles {sorted(expected_roles)}",
    )
    for role, (expected_model, expected_variant, expected_temperature) in expected_roles.items():
        entry = qwen.get(role, {}) if isinstance(qwen, dict) else {}
        require(
            f"Qwen {role} primary model",
            first_model(entry) == expected_model,
            f"expected {expected_model}",
        )
        require(
            f"Qwen {role} variant",
            entry.get("variant") == expected_variant,
            f"expected {expected_variant}",
        )
        if expected_temperature is None:
            require(
                f"Qwen {role} has no explicit temperature",
                "temperature" not in entry,
                "the Qwen xhigh orchestrator must not set temperature",
            )
        else:
            require(
                f"Qwen {role} temperature",
                entry.get("temperature") == expected_temperature,
                f"expected {expected_temperature}",
            )

    require(
        "exact Qwen council composition",
        council_presets.get("qwen") == QWEN_COUNCIL_SPEC
        if isinstance(council_presets, dict) else False,
        "expected Qwen preview xhigh, GPT-5.5 Fast xhigh, and DeepSeek V4 Pro max",
    )

    qwen_selector_paths = {
        path: value
        for path, value in collect_string_paths(slim)
        if value == QWEN_MODEL_REF
    }
    expected_selector_paths = {
        "presets.qwen.orchestrator.model[0]": QWEN_MODEL_REF,
        "council.presets.qwen.reviewer-1.model": QWEN_MODEL_REF,
    }
    require(
        "exact built-in Qwen preview selector paths",
        qwen_selector_paths == expected_selector_paths,
        "use alibaba-token-plan/qwen3.8-max-preview exactly; no stable alias exists; "
        f"got {qwen_selector_paths}",
    )

    kimi = presets.get("kimi", {}) if isinstance(presets, dict) else {}
    normalized_qwen = copy.deepcopy(qwen) if isinstance(qwen, dict) else {}
    normalized_orchestrator = normalized_qwen.get("orchestrator", {})
    normalized_models = normalized_orchestrator.get("model")
    if isinstance(normalized_models, list) and normalized_models:
        normalized_models[0] = KIMI_MODEL_REF
    elif isinstance(normalized_models, str):
        normalized_orchestrator["model"] = KIMI_MODEL_REF
    normalized_orchestrator.pop("variant", None)
    require(
        "Qwen agent structure matches public Kimi except direct lead substitution",
        normalized_qwen == kimi,
        "Qwen must retain Kimi fallbacks, roles, temperatures, skills, and MCPs",
    )

    kimi_council = (
        council_presets.get("kimi", {}) if isinstance(council_presets, dict) else {}
    )
    normalized_qwen_council = copy.deepcopy(
        council_presets.get("qwen", {}) if isinstance(council_presets, dict) else {}
    )
    normalized_reviewer = normalized_qwen_council.get("reviewer-1", {})
    normalized_reviewer["model"] = KIMI_MODEL_REF
    normalized_reviewer.pop("variant", None)
    require(
        "Qwen council structure matches public Kimi except direct reviewer substitution",
        normalized_qwen_council == kimi_council,
        "only reviewer-1 may differ from the public Kimi council",
    )

    qwen_gpt_refs = [
        (path, value)
        for path, value in collect_string_paths({
            "preset": qwen,
            "council": council_presets.get("qwen", {})
            if isinstance(council_presets, dict) else {},
        })
        if value.startswith("openai/gpt-") and "-fast" not in value
    ]
    require(
        "all Qwen GPT routes use Fast/Priority models",
        not qwen_gpt_refs,
        f"non-fast GPT references: {qwen_gpt_refs}",
    )

    if expected_default is not None:
        require(
            "expected Qwen-support default preset",
            slim.get("preset") == expected_default
            and slim.get("council", {}).get("default_preset") == expected_default,
            f"expected top-level and council default {expected_default!r}",
        )

    return errors, warnings


def check_glm_alibaba_profile(
    core: dict,
    slim: dict,
    *,
    expected_default: str | None = None,
) -> tuple[int, int]:
    """Validate the built-in GLM-Alibaba preset (GLM-5.2 via Alibaba Token Plan).

    GLM-5.2 is the same model as the Z.AI `custom` lead, served through the
    built-in Alibaba Token Plan adapter (/connect) instead of the Z.AI provider.
    The preset mirrors `custom` except for the GLM source: GLM leads the
    orchestrator and librarian (max variant, 0.8 temperature) and reviewer-1,
    while the non-GLM roles use OpenAI Sol/Terra and DeepSeek council.
    """
    errors = warnings = 0

    def require(label: str, predicate: bool, detail: str) -> None:
        nonlocal errors, warnings
        errors, warnings = check(
            "CRITICAL", label, predicate, detail, errors, warnings
        )

    def first_model(entry: dict) -> str | None:
        value = entry.get("model") if isinstance(entry, dict) else None
        if isinstance(value, list) and value:
            first = value[0]
            return first.get("id") if isinstance(first, dict) else first
        return value if isinstance(value, str) else None

    def collect_string_paths(value, path: str = "") -> list[tuple[str, str]]:
        found = []
        if isinstance(value, str):
            found.append((path, value))
        elif isinstance(value, list):
            for index, item in enumerate(value):
                found.extend(collect_string_paths(item, f"{path}[{index}]"))
        elif isinstance(value, dict):
            for key, item in value.items():
                child = f"{path}.{key}" if path else key
                found.extend(collect_string_paths(item, child))
        return found

    providers = core.get("provider", {})
    require(
        "built-in GLM-Alibaba adds no explicit core provider",
        isinstance(providers, dict) and "alibaba-token-plan" not in providers,
        "GLM-5.2 is served by the built-in Alibaba Token Plan adapter via "
        "/connect; no explicit alibaba-token-plan provider block is allowed",
    )

    presets, e, w = presets_section(slim)
    errors += e
    warnings += w
    council_presets = slim.get("council", {}).get("presets", {})
    require(
        "exact ten agent presets for GLM-Alibaba",
        isinstance(presets, dict) and set(presets) == EXPECTED_PRESETS,
        f"expected {sorted(EXPECTED_PRESETS)}",
    )
    require(
        "exact ten council presets for GLM-Alibaba",
        isinstance(council_presets, dict)
        and set(council_presets) == EXPECTED_PRESETS,
        f"expected {sorted(EXPECTED_PRESETS)}",
    )

    glm = presets.get("glm-alibaba", {}) if isinstance(presets, dict) else {}
    expected_roles = {
        "orchestrator": (GLM_ALIBABA_MODEL_REF, "max", 0.8),
        "oracle": ("openai/gpt-5.6-sol", "max", 0.2),
        "explorer": ("openai/gpt-5.6-terra", "xhigh", 0.1),
        "librarian": (GLM_ALIBABA_MODEL_REF, "max", 0.8),
        "fixer": ("openai/gpt-5.6-sol", "xhigh", 0.2),
        "designer": ("openai/gpt-5.6-terra", "xhigh", 0.6),
        "observer": ("openai/gpt-5.6-terra", "xhigh", 0.2),
        "council": ("deepseek/deepseek-v4-pro", "max", 1.0),
    }
    require(
        "exact GLM-Alibaba preset roles",
        isinstance(glm, dict) and set(glm) == set(expected_roles),
        f"expected roles {sorted(expected_roles)}",
    )
    for role, (expected_model, expected_variant, expected_temperature) in expected_roles.items():
        entry = glm.get(role, {}) if isinstance(glm, dict) else {}
        require(
            f"GLM-Alibaba {role} primary model",
            first_model(entry) == expected_model,
            f"expected {expected_model}",
        )
        require(
            f"GLM-Alibaba {role} variant",
            entry.get("variant") == expected_variant,
            f"expected {expected_variant}",
        )
        require(
            f"GLM-Alibaba {role} temperature",
            entry.get("temperature") == expected_temperature,
            f"expected {expected_temperature}",
        )

    require(
        "exact GLM-Alibaba council composition",
        council_presets.get("glm-alibaba") == GLM_ALIBABA_COUNCIL_SPEC
        if isinstance(council_presets, dict) else False,
        "expected GLM-5.2 max, GPT-5.6 Sol xhigh, and Claude Sonnet 4.6",
    )

    glm_selector_paths = {
        path: value
        for path, value in collect_string_paths({
            "preset": glm,
            "council": council_presets.get("glm-alibaba", {})
            if isinstance(council_presets, dict) else {},
        })
        if value == GLM_ALIBABA_MODEL_REF
    }
    expected_selector_paths = {
        "preset.orchestrator.model[0]": GLM_ALIBABA_MODEL_REF,
        "preset.librarian.model[0]": GLM_ALIBABA_MODEL_REF,
        "council.reviewer-1.model": GLM_ALIBABA_MODEL_REF,
    }
    require(
        "exact built-in GLM-Alibaba selector paths",
        glm_selector_paths == expected_selector_paths,
        "use alibaba-token-plan/glm-5.2 exactly at orchestrator, librarian, and "
        f"reviewer-1; got {glm_selector_paths}",
    )

    if expected_default is not None:
        require(
            "expected GLM-Alibaba-support default preset",
            slim.get("preset") == expected_default
            and slim.get("council", {}).get("default_preset") == expected_default,
            f"expected top-level and council default {expected_default!r}",
        )

    return errors, warnings


def check_openai_fast_parity(
    core: dict,
    slim: dict,
    *,
    expected_default: str | None = None,
    baseline: dict | None = None,
    require_fast: bool = False,
) -> tuple[int, int]:
    """Skip absent Fast config by default; reject partial or invalid config."""
    errors = warnings = 0

    def require(label: str, predicate: bool, detail: str) -> None:
        nonlocal errors, warnings
        errors, warnings = check(
            "CRITICAL", label, predicate, detail, errors, warnings
        )

    def normalize_fast_refs(value):
        if isinstance(value, str):
            return OPENAI_FAST_REFERENCE_EQUIVALENCE.get(value, value)
        if isinstance(value, list):
            return [normalize_fast_refs(item) for item in value]
        if isinstance(value, dict):
            return {key: normalize_fast_refs(item) for key, item in value.items()}
        return value

    base_openai_refs = frozenset(OPENAI_FAST_REFERENCE_EQUIVALENCE.values())

    def find_base_openai_refs(value) -> set[str]:
        if isinstance(value, str):
            return {value} if value in base_openai_refs else set()
        if isinstance(value, list):
            found = set()
            for item in value:
                found.update(find_base_openai_refs(item))
            return found
        if isinstance(value, dict):
            found = set()
            for item in value.values():
                found.update(find_base_openai_refs(item))
            return found
        return set()

    models = core.get("provider", {}).get("openai", {}).get("models", {})
    presets, e, w = presets_section(slim)
    errors += e
    warnings += w
    council_presets = slim.get("council", {}).get("presets", {})
    surfaces = {
        **{f"provider.{fast_id}": fast_id in models for fast_id in OPENAI_FAST_SPEC},
        "presets.openai-fast": "openai-fast" in presets,
        "council.openai-fast": "openai-fast" in council_presets,
    }
    if not any(surfaces.values()):
        if require_fast:
            require(
                "OpenAI Fast configuration required",
                False,
                "all Fast provider and preset surfaces are absent",
            )
        return errors, warnings

    require(
        "complete OpenAI Fast configuration",
        all(surfaces.values()),
        "all configured Fast provider aliases, agent preset, and council preset must be present together",
    )
    if not all(surfaces.values()):
        return errors, warnings

    agent_base_refs = find_base_openai_refs(presets["openai-fast"])
    require(
        "openai-fast agent direction",
        not agent_base_refs,
        f"base OpenAI IDs are forbidden: {sorted(agent_base_refs)}",
    )

    council_base_refs = find_base_openai_refs(council_presets["openai-fast"])
    require(
        "openai-fast council direction",
        not council_base_refs,
        f"base OpenAI IDs are forbidden: {sorted(council_base_refs)}",
    )

    require(
        "openai-fast agent parity",
        "openai" in presets
        and normalize_fast_refs(presets["openai-fast"]) == presets.get("openai"),
        "normalized openai-fast agent tree must equal openai",
    )

    require(
        "openai-fast council parity",
        "openai" in council_presets
        and normalize_fast_refs(council_presets["openai-fast"])
        == council_presets.get("openai"),
        "normalized openai-fast council reviewers must equal openai",
    )

    def field_value(model: dict, path: tuple[str, ...]):
        value = model
        for key in path:
            if not isinstance(value, dict):
                return None
            value = value.get(key)
        return value

    for fast_id, spec in OPENAI_FAST_SPEC.items():
        fast = models[fast_id]
        base_id = spec["base"]
        require(
            f"OpenAI Fast alias object: {fast_id}",
            isinstance(fast, dict),
            "expected an object",
        )
        if not isinstance(fast, dict):
            continue
        for path, expected, label in spec["fields"]:
            require(
                f"OpenAI Fast {label}: {fast_id}",
                field_value(fast, path) == expected,
                f"expected {'.'.join(path)}={expected!r}",
            )

        normalized_fast = copy.deepcopy(fast)
        normalized_fast.pop("id", None)
        normalized_fast.pop("name", None)
        if isinstance(normalized_fast.get("options"), dict):
            normalized_fast["options"].pop("serviceTier", None)
            if not normalized_fast["options"]:
                normalized_fast.pop("options")
        require(
            f"OpenAI Fast provider parity: {fast_id}",
            normalized_fast == models.get(base_id),
            f"alias must otherwise equal {base_id}",
        )

    require(
        "preset/council default parity",
        slim.get("preset") == slim.get("council", {}).get("default_preset"),
        "top-level and council defaults must match",
    )
    if expected_default is not None:
        require(
            "expected default preset",
            slim.get("preset") == expected_default,
            f"expected {expected_default!r}",
        )

    if baseline is not None:
        existing_presets = {
            name: value
            for name, value in presets.items()
            if name not in {"openai-fast", "kimi", "qwen"}
        }
        existing_council = {
            name: value
            for name, value in council_presets.items()
            if name not in {"openai-fast", "kimi", "qwen"}
        }
        require(
            "pre-existing preset baseline",
            existing_presets == baseline.get("presets"),
            "a pre-existing generated preset changed",
        )
        require(
            "pre-existing council baseline",
            existing_council == baseline.get("councilPresets"),
            "a pre-existing council preset changed",
        )
        require(
            "baseline default preset",
            slim.get("preset") == baseline.get("defaultPreset"),
            "top-level default changed from checkpoint",
        )
        require(
            "baseline council default",
            slim.get("council", {}).get("default_preset")
            == baseline.get("councilDefault"),
            "council default changed from checkpoint",
        )
        base_models = baseline.get("baseModels", {})
        require(
            "baseline OpenAI Sol provider object",
            models.get("gpt-5.6-sol") == base_models.get("sol"),
            "base Sol provider object changed from checkpoint",
        )
        require(
            "baseline OpenAI Terra provider object",
            models.get("gpt-5.6-terra") == base_models.get("terra"),
            "base Terra provider object changed from checkpoint",
        )
        require(
            "baseline OpenAI Luna provider object",
            models.get("gpt-5.6-luna") == base_models.get("luna"),
            "base Luna provider object changed from checkpoint",
        )
        require(
            "baseline OpenAI GPT-5.5 provider object",
            models.get("gpt-5.5") == base_models.get("gpt-5.5"),
            "base GPT-5.5 provider object changed from checkpoint",
        )

    return errors, warnings


def discover_self_test_configs() -> tuple[Path, Path, Path, str | None]:
    """Find the complete repo or installed-root config set for self-tests."""
    root = Path(__file__).resolve().parent.parent
    candidates = (
        (
            "repository",
            root / "config" / "opencode.json",
            root / "config" / "oh-my-opencode-slim.json",
            root / "config" / "tui.json",
            "balanced",
        ),
        (
            "installed",
            root / "opencode.json",
            root / "oh-my-opencode-slim.json",
            root / "tui.json",
            None,
        ),
    )
    for _layout, core_path, slim_path, tui_path, expected_default in candidates:
        if core_path.is_file() and slim_path.is_file() and tui_path.is_file():
            return core_path, slim_path, tui_path, expected_default

    attempted = "; ".join(
        f"{layout}: {core_path}, {slim_path}, {tui_path}"
        for layout, core_path, slim_path, tui_path, _expected_default in candidates
    )
    raise FileNotFoundError(
        f"Self-test requires a complete repository or installed config pair; tried {attempted}"
    )


def run_self_test() -> int:
    """Exercise model references, OpenAI Fast parity, and public mixed presets."""
    core = {"provider": {"test": {"models": {"one": {}, "two": {}}}}}
    valid = {
        "council": {"presets": {"test": {"reviewer": {"model": [
            "test/one",
            {"id": "test/two", "variant": "high"},
        ]}}}},
    }
    valid_errors, _ = check_referential_integrity(core, valid)
    assert valid_errors == 0, "valid mixed council array was rejected"

    builtin_qwen = {
        "presets": {
            "qwen": {"orchestrator": {"model": QWEN_MODEL_REF}},
        },
    }
    builtin_qwen_errors, _ = check_referential_integrity(core, builtin_qwen)
    assert builtin_qwen_errors == 0, "built-in Qwen selector was rejected"
    for invalid_qwen_ref in (
        "alibaba-token-plan/qwen3.8-max-prevew",
        "alibaba-token-plan/qwen3.8-max",
    ):
        invalid_qwen = copy.deepcopy(builtin_qwen)
        invalid_qwen["presets"]["qwen"]["orchestrator"]["model"] = invalid_qwen_ref
        with contextlib.redirect_stdout(io.StringIO()):
            invalid_qwen_errors, _ = check_referential_integrity(core, invalid_qwen)
        assert invalid_qwen_errors > 0, (
            f"invalid Qwen selector was accepted: {invalid_qwen_ref}"
        )

    malformed = {
        "council": {"presets": {"test": {"reviewer": {"model": [
            "test/one", "", 7, ["test/one"], {"id": ""},
            {"id": "test/two", "variant": 7},
        ]}}}},
    }
    with contextlib.redirect_stdout(io.StringIO()):
        malformed_errors, _ = check_referential_integrity(core, malformed)
    assert malformed_errors > 0, "malformed model references were accepted"
    _, top_level_object_issues = normalize_model_ref({"id": "test/one"})
    assert top_level_object_issues, "top-level model object was accepted"
    def build_model(fields) -> dict:
        model = {}
        for path, value, _label in fields:
            target = model
            for key in path[:-1]:
                target = target.setdefault(key, {})
            target[path[-1]] = value
        return model

    def base_model(spec: dict) -> dict:
        model = build_model(spec["fields"])
        model.pop("id")
        model.pop("name")
        model["options"].pop("serviceTier")
        if not model["options"]:
            model.pop("options")
        return model

    parity_core = {"provider": {"openai": {"models": {}}}}
    parity_models = parity_core["provider"]["openai"]["models"]
    for fast_id, fast_spec in OPENAI_FAST_SPEC.items():
        parity_models[fast_spec["base"]] = base_model(fast_spec)
        parity_models[fast_id] = build_model(fast_spec["fields"])
    openai_agent = {
        "orchestrator": {
            "model": ["openai/gpt-5.6-sol", "test/fallback"],
            "variant": "xhigh",
        },
        "librarian": {
            "model": [
                "openai/gpt-5.6-sol",
                {"id": "openai/gpt-5.6-terra", "variant": "xhigh"},
            ],
            "variant": "medium",
        },
        "designer": {"model": "openai/gpt-5.6-luna", "variant": "xhigh"},
        "oracle": {"model": "openai/gpt-5.5", "variant": "xhigh"},
    }
    fast_agent = copy.deepcopy(openai_agent)
    fast_agent["orchestrator"]["model"][0] = "openai/gpt-5.6-sol-fast"
    fast_agent["librarian"]["model"][0] = "openai/gpt-5.6-sol-fast"
    fast_agent["librarian"]["model"][1]["id"] = "openai/gpt-5.6-terra-fast"
    fast_agent["designer"]["model"] = "openai/gpt-5.6-luna-fast"
    fast_agent["oracle"]["model"] = "openai/gpt-5.5-fast"
    reviewers = {
        "reviewer-1": {"model": "openai/gpt-5.6-sol"},
        "reviewer-2": {"model": [
            "openai/gpt-5.5",
            {"id": "openai/gpt-5.6-terra", "variant": "high"},
            "openai/gpt-5.6-luna",
            "test/reviewer",
        ]},
    }
    fast_reviewers = copy.deepcopy(reviewers)
    fast_reviewers["reviewer-1"]["model"] = "openai/gpt-5.6-sol-fast"
    fast_reviewers["reviewer-2"]["model"][0] = "openai/gpt-5.5-fast"
    fast_reviewers["reviewer-2"]["model"][1]["id"] = "openai/gpt-5.6-terra-fast"
    fast_reviewers["reviewer-2"]["model"][2] = "openai/gpt-5.6-luna-fast"
    parity_slim = {
        "preset": "openai",
        "presets": {
            "openai": openai_agent,
            "openai-fast": fast_agent,
            "balanced": {"orchestrator": {"model": "test/fallback"}},
        },
        "council": {
            "default_preset": "openai",
            "presets": {
                "openai": reviewers,
                "openai-fast": fast_reviewers,
                "balanced": {"reviewer-1": {"model": "test/reviewer"}},
            },
        },
    }
    baseline = {
        "defaultPreset": "openai",
        "presets": {
            "openai": copy.deepcopy(openai_agent),
            "balanced": {"orchestrator": {"model": "test/fallback"}},
        },
        "councilDefault": "openai",
        "councilPresets": {
            "openai": copy.deepcopy(reviewers),
            "balanced": {"reviewer-1": {"model": "test/reviewer"}},
        },
        "baseModels": {
            "sol": copy.deepcopy(parity_models["gpt-5.6-sol"]),
            "terra": copy.deepcopy(parity_models["gpt-5.6-terra"]),
            "luna": copy.deepcopy(parity_models["gpt-5.6-luna"]),
            "gpt-5.5": copy.deepcopy(parity_models["gpt-5.5"]),
        },
    }
    parity_errors, _ = check_openai_fast_parity(
        parity_core,
        parity_slim,
        expected_default="openai",
        baseline=baseline,
        require_fast=True,
    )
    assert parity_errors == 0, "valid OpenAI Fast parity fixture was rejected"

    absent_core = copy.deepcopy(parity_core)
    absent_slim = copy.deepcopy(parity_slim)
    for fast_id in OPENAI_FAST_SPEC:
        absent_core["provider"]["openai"]["models"].pop(fast_id)
    absent_slim["presets"].pop("openai-fast")
    absent_slim["council"]["presets"].pop("openai-fast")
    assert check_openai_fast_parity(absent_core, absent_slim)[0] == 0
    with contextlib.redirect_stdout(io.StringIO()):
        absent_required = check_openai_fast_parity(
            absent_core, absent_slim, require_fast=True
        )[0]
        partial_core = copy.deepcopy(absent_core)
        first_fast = next(iter(OPENAI_FAST_SPEC))
        partial_core["provider"]["openai"]["models"][first_fast] = copy.deepcopy(
            parity_models[first_fast]
        )
        partial_errors = check_openai_fast_parity(partial_core, absent_slim)[0]
    assert absent_required > 0, "required entirely absent Fast config was accepted"
    assert partial_errors > 0, "partial Fast config was accepted"

    missing = object()
    alias_path = ("provider", "openai", "models", "gpt-5.6-sol-fast")
    field_mutations = (
        ("id", ("id",), "wrong"),
        ("context", ("limit", "context"), 1),
        ("input", ("limit", "input"), 1),
        ("output", ("limit", "output"), 1),
        ("xhigh", ("options", "reasoningEffort"), "high"),
        ("service tier", ("options", "serviceTier"), "default"),
        ("max", ("variants", "max", "reasoningEffort"), "xhigh"),
    )
    mutations = [
        case
        for label, path, wrong in field_mutations
        for case in (
            (f"wrong {label}", "core", alias_path + path, wrong),
            (f"missing {label}", "core", alias_path + path, missing),
        )
    ] + [
        ("literal fast tier", "core", alias_path + ("options", "serviceTier"), "fast"),
        ("agent drift", "slim", ("presets", "openai-fast", "orchestrator", "variant"), "high"),
        ("council drift", "slim", ("council", "presets", "openai-fast", "reviewer-1", "model"), "wrong"),
        ("default drift", "slim", ("preset",), "balanced"),
        ("existing preset drift", "slim", ("presets", "balanced", "orchestrator", "model"), "wrong"),
    ]
    assert len(mutations) == 19

    def mutate(root: dict, path: tuple[str, ...], value) -> None:
        target = root
        for key in path[:-1]:
            target = target[key]
        if value is missing:
            target.pop(path[-1], None)
        else:
            target[path[-1]] = value

    for name, target_name, path, value in mutations:
        mutated_core = copy.deepcopy(parity_core)
        mutated_slim = copy.deepcopy(parity_slim)
        mutate(mutated_core if target_name == "core" else mutated_slim, path, value)
        with contextlib.redirect_stdout(io.StringIO()):
            mutation_errors, _ = check_openai_fast_parity(
                mutated_core,
                mutated_slim,
                expected_default="openai",
                baseline=baseline,
                require_fast=True,
            )
        assert mutation_errors > 0, f"negative mutation was accepted: {name}"

    agent_shapes = {
        "agent string": lambda base: {"model": base},
        "agent list entry": lambda base: {"model": ["test/fallback", base]},
        "agent dict id": lambda base: {
            "model": [{"id": base, "variant": "high"}]
        },
    }
    directional_mutations = 0
    for base in OPENAI_FAST_REFERENCE_EQUIVALENCE.values():
        for label, build_shape in agent_shapes.items():
            mutated_slim = copy.deepcopy(parity_slim)
            shape = build_shape(base)
            mutated_slim["presets"]["openai"]["directional"] = copy.deepcopy(shape)
            mutated_slim["presets"]["openai-fast"]["directional"] = shape
            with contextlib.redirect_stdout(io.StringIO()):
                directional_errors, _ = check_openai_fast_parity(
                    parity_core,
                    mutated_slim,
                    expected_default="openai",
                    require_fast=True,
                )
            assert directional_errors == 1, (
                f"{label} did not directionally reject {base}"
            )
            directional_mutations += 1

        mutated_slim = copy.deepcopy(parity_slim)
        reviewer = {
            "model": ["test/reviewer", {"id": base, "variant": "high"}]
        }
        mutated_slim["council"]["presets"]["openai"]["directional"] = (
            copy.deepcopy(reviewer)
        )
        mutated_slim["council"]["presets"]["openai-fast"]["directional"] = reviewer
        with contextlib.redirect_stdout(io.StringIO()):
            directional_errors, _ = check_openai_fast_parity(
                parity_core,
                mutated_slim,
                expected_default="openai",
                require_fast=True,
            )
        assert directional_errors == 1, (
            f"council structure did not directionally reject {base}"
        )
        directional_mutations += 1
    assert directional_mutations == 16

    generator_path = Path(__file__).with_name("model-profile.py")
    spec = importlib.util.spec_from_file_location("model_profile_self_test", generator_path)
    assert spec and spec.loader, f"cannot load generator: {generator_path}"
    generator = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(generator)
    approved_dedupe = OPENAI_FAST_REFERENCE_EQUIVALENCE
    approved_aliases = {base: fast for fast, base in approved_dedupe.items()}
    assert generator.FAST_MODEL_DEDUPE_EQUIVALENCE == approved_dedupe
    assert generator.KIMI_COUNCIL_MODEL_ALIASES == approved_aliases
    assert generator.QWEN_COUNCIL_MODEL_ALIASES == approved_aliases
    assert generator.OMO_VERSION == OMO_VERSION, (
        f"generator targets {generator.OMO_VERSION}, doctor validates {OMO_VERSION}"
    )
    assert generator.WEBSEARCH_PERMISSIONS == WEBSEARCH_PERMISSION_MATRIX, (
        "generator websearch permission matrix drifted from the doctor contract"
    )
    generated_fallback = generator.build_full_config({"presets": {}})["fallback"]
    assert generated_fallback == EXPECTED_FALLBACK, (
        f"generator fallback drifted: {generated_fallback!r}"
    )
    generated_background = generator.build_full_config({"presets": {}})["backgroundJobs"]
    assert generated_background == EXPECTED_BACKGROUND_JOBS, (
        f"generator backgroundJobs drifted: {generated_background!r}"
    )

    with tempfile.TemporaryDirectory(prefix="model-profile-self-test-") as tmp:
        tmp_path = Path(tmp)
        profile_path = tmp_path / "profile.jsonc"
        output_path = tmp_path / "output.json"
        profile_path.write_text('{"preset":"custom","presets":{}}\n', encoding="utf-8")
        stdout = io.StringIO()
        original_argv = generator.sys.argv
        try:
            generator.sys.argv = [str(generator_path), str(profile_path)]
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(io.StringIO()):
                assert generator.main() == 0
            generator.sys.argv = [str(generator_path), str(profile_path), str(output_path)]
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                assert generator.main() == 0
        finally:
            generator.sys.argv = original_argv
        stdout_bytes = stdout.getvalue().encode("utf-8")
        assert stdout_bytes == output_path.read_bytes(), (
            "stdout and output-file generator modes differ"
        )
        assert stdout_bytes.endswith(b"\n") and not stdout_bytes.endswith(b"\n\n"), (
            "generator stdout must end in exactly one newline"
        )

    null_variant = generator.build_agent_config(
        "fixer", {"model": KIMI_MODEL_REF, "variant": None}, {"fixer": []}
    )
    assert "variant" not in null_variant, "explicit null variant was emitted"
    assert "temperature" not in null_variant, "absent temperature was emitted"
    non_null_variant = generator.build_agent_config(
        "fixer", {"model": KIMI_MODEL_REF, "variant": "max"}, {"fixer": []}
    )
    assert non_null_variant["variant"] == "max", "non-null variant changed"
    default_variant = generator.build_agent_config(
        "fixer", {"model": KIMI_MODEL_REF}, {"fixer": []}
    )
    assert default_variant["variant"] == "high", "default variant behavior changed"

    def generated_models(candidates: list[str]):
        config = generator.build_agent_config(
            "orchestrator",
            {"model": candidates[0]},
            {"orchestrator": candidates[1:]},
        )
        return config["model"]

    for fast, base in approved_dedupe.items():
        assert generated_models([fast, base]) == fast, f"[Fast, base] rewrote {fast}"
        assert generated_models([base, fast]) == base, f"[base, Fast] rewrote {base}"
    unrelated = ["example/model-fast", "example/model"]
    assert generated_models(unrelated) == unrelated, "unrelated -fast ID was de-duplicated"

    base_candidates = [
        "openai/gpt-5.6-sol",
        {"id": "openai/gpt-5.6-terra", "variant": "xhigh"},
        "openai/gpt-5.6-luna",
        "openai/gpt-5.5",
        "example/model",
    ]
    mapped_models = generator.build_presets(
        {"openai-fast": {"designer": {"model": base_candidates[0]}}},
        {"designer": base_candidates[1:]},
    )["openai-fast"]["designer"]["model"]
    assert mapped_models == [
        "openai/gpt-5.6-sol-fast",
        {"id": "openai/gpt-5.6-terra-fast", "variant": "xhigh"},
        "openai/gpt-5.6-luna-fast",
        "openai/gpt-5.5-fast",
        "example/model",
    ], "OpenAI Fast candidate mapping lost aliases or per-model fields"

    generated_council = generator.build_council({
        "presets": {
            "openai": copy.deepcopy(reviewers),
            "openai-fast": copy.deepcopy(reviewers),
            "kimi": copy.deepcopy(reviewers),
            "qwen": copy.deepcopy(reviewers),
        },
    })["presets"]
    assert generated_council["openai"] == reviewers
    assert generated_council["openai-fast"] == fast_reviewers
    assert generated_council["kimi"] == fast_reviewers
    assert generated_council["qwen"] == fast_reviewers

    default_kimi_council = generator.build_council(None)["presets"]["kimi"]
    assert default_kimi_council == KIMI_COUNCIL_SPEC, (
        "default Kimi council drifted from the exact Fast/Priority contract"
    )
    default_qwen_council = generator.build_council(None)["presets"]["qwen"]
    assert default_qwen_council == QWEN_COUNCIL_SPEC, (
        "default Qwen council drifted from the exact Fast/Priority contract"
    )
    default_glm_alibaba_council = generator.build_council(None)["presets"]["glm-alibaba"]
    assert default_glm_alibaba_council == GLM_ALIBABA_COUNCIL_SPEC, (
        "default GLM-Alibaba council drifted from the exact GLM/Sol/Claude contract"
    )

    def collect_openai_gpt_refs(value) -> list[str]:
        if isinstance(value, str):
            return [value] if value.startswith("openai/gpt-") else []
        if isinstance(value, list):
            return [ref for item in value for ref in collect_openai_gpt_refs(item)]
        if isinstance(value, dict):
            return [ref for item in value.values() for ref in collect_openai_gpt_refs(item)]
        return []

    default_kimi_gpt_refs = collect_openai_gpt_refs(default_kimi_council)
    assert default_kimi_gpt_refs and all(
        "-fast" in ref for ref in default_kimi_gpt_refs
    ), f"default Kimi council retained non-fast GPT refs: {default_kimi_gpt_refs}"

    core_path, slim_path, tui_path, expected_default = discover_self_test_configs()
    public_core = load_json(str(core_path))
    public_slim = load_json(str(slim_path))
    public_tui = load_json(str(tui_path))
    if expected_default is None:
        expected_default = public_slim.get("preset")
        assert isinstance(expected_default, str) and expected_default, (
            "installed config must declare a non-empty default preset"
        )
    public_omo_errors, _ = check_omo_contract(
        public_core, public_slim, public_tui
    )
    assert public_omo_errors == 0, (
        f"valid public omo-slim {OMO_VERSION} contract was rejected"
    )
    public_errors, _ = check_kimi_profile(
        public_core, public_slim, expected_default=expected_default
    )
    assert public_errors == 0, "valid public Kimi profile was rejected"
    public_qwen_errors, _ = check_qwen_profile(
        public_core, public_slim, expected_default=expected_default
    )
    assert public_qwen_errors == 0, "valid public Qwen profile was rejected"
    public_glm_alibaba_errors, _ = check_glm_alibaba_profile(
        public_core, public_slim, expected_default=expected_default
    )
    assert public_glm_alibaba_errors == 0, (
        "valid public GLM-Alibaba profile was rejected"
    )

    def assert_omo_mutation_rejected(name: str, edit) -> None:
        mutated_core = copy.deepcopy(public_core)
        mutated_slim = copy.deepcopy(public_slim)
        mutated_tui = copy.deepcopy(public_tui)
        edit(mutated_core, mutated_slim, mutated_tui)
        with contextlib.redirect_stdout(io.StringIO()):
            mutation_errors, _ = check_omo_contract(
                mutated_core, mutated_slim, mutated_tui
            )
        assert mutation_errors > 0, f"omo mutation was accepted: {name}"

    omo_mutations = {
        "stale core pin": lambda core, _slim, _tui: core.update(
            plugin=[f"oh-my-opencode-slim@{PREVIOUS_OMO_VERSION}"]
        ),
        "stale TUI pin": lambda _core, _slim, tui: tui.update(
            plugin=[f"oh-my-opencode-slim@{PREVIOUS_OMO_VERSION}"]
        ),
        "stale schema": lambda _core, slim, _tui: slim.update(
            {"$schema": f"https://unpkg.com/oh-my-opencode-slim@{PREVIOUS_OMO_VERSION}/oh-my-opencode-slim.schema.json"}
        ),
        "removed top-level tmux": lambda _core, slim, _tui: slim.update(
            tmux={"enabled": True}
        ),
        "removed top-level interview": lambda _core, slim, _tui: slim.update(
            interview={"maxQuestions": 2}
        ),
        "removed top-level plugin websearch": lambda _core, slim, _tui: slim.update(
            websearch={"provider": "exa"}
        ),
        "explicit optional webfetch": lambda _core, slim, _tui: slim.update(
            webfetch={"enabled": True}
        ),
        **{
            f"legacy fallback key {key}": (
                lambda _core, slim, _tui, legacy_key=key: slim["fallback"].update(
                    {legacy_key: 1}
                )
            )
            for key in sorted(LEGACY_FALLBACK_KEYS)
        },
        "fallback chains key": lambda _core, slim, _tui: slim["fallback"].update(
            chains={"orchestrator": ["test/one"]}
        ),
        "fallback value drift": lambda _core, slim, _tui: slim["fallback"].update(
            maxRetries=5
        ),
        "plugin websearch MCP value": lambda _core, slim, _tui: (
            slim["presets"]["balanced"]["orchestrator"]["mcps"].append("websearch")
        ),
        "search allow denied on orchestrator": lambda _core, slim, _tui: (
            slim["presets"]["balanced"]["orchestrator"]
            .update(permission={"websearch": "deny"})
        ),
        "search deny granted on explorer": lambda _core, slim, _tui: (
            slim["presets"]["balanced"]["explorer"]
            .update(permission={"websearch": "allow"})
        ),
        "search permission missing on fixer": lambda _core, slim, _tui: (
            slim["presets"]["balanced"]["fixer"].pop("permission")
        ),
        "search permission widened on oracle": lambda _core, slim, _tui: (
            slim["presets"]["balanced"]["oracle"]
            .update(permission={"websearch": "allow", "webfetch": "allow"})
        ),
        "search override on council role": lambda _core, slim, _tui: (
            slim["presets"]["balanced"]["council"]
            .update(permission={"websearch": "deny"})
        ),
        "explicit background strategy": (
            lambda _core, slim, _tui: slim["backgroundJobs"].update(
                strategy="latest"
            )
        ),
        "explicit background snapshot count": (
            lambda _core, slim, _tui: slim["backgroundJobs"].update(
                maxRetainedSnapshots=20
            )
        ),
        "idle background continuation": (
            lambda _core, slim, _tui: slim["backgroundJobs"].update(
                continueOnIdle=True
            )
        ),
        "configured background value drift": (
            lambda _core, slim, _tui: slim["backgroundJobs"].update(
                maxSessionsPerAgent=3
            )
        ),
        **{
            f"optional background field {key}": (
                lambda _core, slim, _tui, field=key: slim["backgroundJobs"].update(
                    {field: 1}
                )
            )
            for key in ("maxContextLines", "wallClockTimeoutMs", "abortGraceMs")
        },
        **{
            f"removed council key {key}": (
                lambda _core, slim, _tui, removed_key=key: slim["council"].update(
                    {removed_key: "stale"}
                )
            )
            for key in REMOVED_COUNCIL_KEYS
        },
    }
    for mutation_name, edit in omo_mutations.items():
        assert_omo_mutation_rejected(mutation_name, edit)

    def assert_kimi_mutation_rejected(name: str, edit) -> None:
        mutated_core = copy.deepcopy(public_core)
        mutated_slim = copy.deepcopy(public_slim)
        edit(mutated_core, mutated_slim)
        with contextlib.redirect_stdout(io.StringIO()):
            mutation_errors, _ = check_kimi_profile(
                mutated_core, mutated_slim, expected_default=expected_default
            )
        assert mutation_errors > 0, f"Kimi mutation was accepted: {name}"

    drift_default = "openai-fast" if expected_default != "openai-fast" else "balanced"
    kimi_mutations = {
        "missing agent preset": lambda _core, slim: slim["presets"].pop("cheap"),
        "missing council preset": lambda _core, slim: slim["council"]["presets"].pop("cheap"),
        "stale direct K3 wire ID": lambda core, _slim: core["provider"]["kimi-for-coding"]["models"]["kimi-k3-1m"].update(id="k3[1m]"),
        "K3 effort drift": lambda core, _slim: core["provider"]["kimi-for-coding"]["models"]["kimi-k3-1m"]["options"].update(effort="high"),
        "OpenRouter K3 limit drift": lambda core, _slim: core["provider"]["openrouter"]["models"]["moonshotai/kimi-k3"]["limit"].update(context=1),
        "Fast Sol-high effort drift": lambda core, _slim: core["provider"]["openai"]["models"]["gpt-5.6-sol-fast-high"]["options"].update(reasoningEffort="xhigh"),
        "Fast Sol-high Priority drift": lambda core, _slim: core["provider"]["openai"]["models"]["gpt-5.6-sol-fast-high"]["options"].update(serviceTier="default"),
        "K3 top-level variant": lambda _core, slim: slim["presets"]["kimi"]["orchestrator"].update(variant="max"),
        "non-kimi direct K3 controls": lambda _core, slim: slim["presets"]["custom"]["designer"].update(model=KIMI_MODEL_REF, variant="max", temperature=1.0),
        "wrong first fallback": lambda _core, slim: slim["presets"]["kimi"]["orchestrator"]["model"].__setitem__(1, "openai/gpt-5.6-sol"),
        "alias in Kimi fixer": lambda _core, slim: slim["presets"]["kimi"]["fixer"]["model"].insert(1, SOL_FAST_HIGH_MODEL_REF),
        "non-fast Kimi council GPT": lambda _core, slim: slim["council"]["presets"]["kimi"]["reviewer-2"].update(model="openai/gpt-5.5"),
        "council drift": lambda _core, slim: slim["council"]["presets"]["kimi"]["reviewer-1"].update(variant="max"),
        "default drift": lambda _core, slim: slim.update(preset=drift_default),
        "active K2 ID": lambda core, _slim: core["provider"]["openrouter"]["models"].update({"moonshotai/kimi-k2.7-code": {}}),
    }
    for mutation_name, edit in kimi_mutations.items():
        assert_kimi_mutation_rejected(mutation_name, edit)

    def assert_qwen_mutation_rejected(name: str, edit) -> None:
        mutated_core = copy.deepcopy(public_core)
        mutated_slim = copy.deepcopy(public_slim)
        edit(mutated_core, mutated_slim)
        with contextlib.redirect_stdout(io.StringIO()):
            mutation_errors, _ = check_qwen_profile(
                mutated_core, mutated_slim, expected_default=expected_default
            )
        assert mutation_errors > 0, f"Qwen mutation was accepted: {name}"

    qwen_mutations = {
        "preview typo": lambda _core, slim: slim["presets"]["qwen"]["orchestrator"]["model"].__setitem__(0, "alibaba-token-plan/qwen3.8-max-prevew"),
        "nonexistent stable alias": lambda _core, slim: slim["presets"]["qwen"]["orchestrator"]["model"].__setitem__(0, "alibaba-token-plan/qwen3.8-max"),
        "lead effort drift": lambda _core, slim: slim["presets"]["qwen"]["orchestrator"].update(variant="medium"),
        "lead temperature added": lambda _core, slim: slim["presets"]["qwen"]["orchestrator"].update(temperature=0.2),
        "inherited fallback drift": lambda _core, slim: slim["presets"]["qwen"]["fixer"]["model"].__setitem__(1, "openrouter/moonshotai/kimi-k3"),
        "support role drift": lambda _core, slim: slim["presets"]["qwen"]["oracle"].update(temperature=0.3),
        "reviewer stable alias": lambda _core, slim: slim["council"]["presets"]["qwen"]["reviewer-1"].update(model="alibaba-token-plan/qwen3.8-max"),
        "reviewer effort drift": lambda _core, slim: slim["council"]["presets"]["qwen"]["reviewer-1"].update(variant="medium"),
        "non-fast council GPT": lambda _core, slim: slim["council"]["presets"]["qwen"]["reviewer-2"].update(model="openai/gpt-5.5"),
        "explicit Alibaba provider": lambda core, _slim: core["provider"].update({"alibaba-token-plan": {"npm": "@ai-sdk/openai-compatible", "models": {}}}),
        "extra OpenRouter model": lambda core, _slim: core["provider"]["openrouter"]["models"].update({"extra-test-model": {}}),
    }
    for mutation_name, edit in qwen_mutations.items():
        assert_qwen_mutation_rejected(mutation_name, edit)

    def assert_glm_alibaba_mutation_rejected(name: str, edit) -> None:
        mutated_core = copy.deepcopy(public_core)
        mutated_slim = copy.deepcopy(public_slim)
        edit(mutated_core, mutated_slim)
        with contextlib.redirect_stdout(io.StringIO()):
            mutation_errors, _ = check_glm_alibaba_profile(
                mutated_core, mutated_slim, expected_default=expected_default
            )
        assert mutation_errors > 0, f"GLM-Alibaba mutation was accepted: {name}"

    glm_alibaba_mutations = {
        "missing agent preset": lambda _core, slim: slim["presets"].pop("cheap"),
        "missing council preset": lambda _core, slim: slim["council"]["presets"].pop("cheap"),
        "explicit Alibaba provider": lambda core, _slim: core["provider"].update({"alibaba-token-plan": {"npm": "@ai-sdk/openai-compatible", "models": {}}}),
        "orchestrator lead drift": lambda _core, slim: slim["presets"]["glm-alibaba"]["orchestrator"]["model"].__setitem__(0, "zai-coding-plan/glm-5.2"),
        "orchestrator variant drift": lambda _core, slim: slim["presets"]["glm-alibaba"]["orchestrator"].update(variant="high"),
        "orchestrator temperature drift": lambda _core, slim: slim["presets"]["glm-alibaba"]["orchestrator"].update(temperature=1.0),
        "librarian lead drift": lambda _core, slim: slim["presets"]["glm-alibaba"]["librarian"]["model"].__setitem__(0, "zai-coding-plan/glm-5.2"),
        "librarian temperature drift": lambda _core, slim: slim["presets"]["glm-alibaba"]["librarian"].update(temperature=1.0),
        "oracle support drift": lambda _core, slim: slim["presets"]["glm-alibaba"]["oracle"].update(temperature=0.3),
        "fixer lead drift": lambda _core, slim: slim["presets"]["glm-alibaba"]["fixer"]["model"].__setitem__(0, "zai-coding-plan/glm-5.2"),
        "reviewer-1 model drift": lambda _core, slim: slim["council"]["presets"]["glm-alibaba"]["reviewer-1"].update(model="zai-coding-plan/glm-5.2"),
        "reviewer-1 variant drift": lambda _core, slim: slim["council"]["presets"]["glm-alibaba"]["reviewer-1"].update(variant="high"),
        "council reviewer-2 drift": lambda _core, slim: slim["council"]["presets"]["glm-alibaba"]["reviewer-2"].update(model="openai/gpt-5.6-sol-fast"),
    }
    for mutation_name, edit in glm_alibaba_mutations.items():
        assert_glm_alibaba_mutation_rejected(mutation_name, edit)

    def build_bun_lock(
        path: Path,
        *,
        root_version: str = EXPECTED_ROOT_OPENCODE_VERSION,
        nested_version: str = EXPECTED_NESTED_OPENCODE_VERSION,
        omo_version: str = OMO_VERSION,
        include_omo: bool = True,
        include_nested: bool = True,
    ) -> None:
        """Realistic bun.lock JSONC: trailing commas, comments, root+nested."""
        nested_entries = ""
        if include_nested:
            nested_entries = "".join(
                f'\n    // nested resolution forced by OMO exact pins\n'
                f'    "oh-my-opencode-slim/{package}": '
                f'["{package}@{nested_version}", "", {{}}, "sha512-nested"],\n'
                for package in OPENCODE_PACKAGES
            )
        omo_entry = ""
        if include_omo:
            omo_entry = (
                f'    "oh-my-opencode-slim": '
                f'["oh-my-opencode-slim@{omo_version}", "", {{}}, "sha512-omo"],\n'
            )
        path.write_text(
            '{\n  "lockfileVersion": 1,\n  "configVersion": 1,\n'
            '  "workspaces": {\n    "": {\n      "dependencies": {\n'
            + "".join(
                f'        "{package}": "{root_version}",\n'
                for package in OPENCODE_PACKAGES
            )
            + f'        "oh-my-opencode-slim": "{omo_version}",\n'
            '      },\n    },\n  },\n  "packages": {\n'
            + "".join(
                f'    "{package}": ["{package}@{root_version}", "", {{}}, "sha512-root"],\n'
                for package in OPENCODE_PACKAGES
            )
            + omo_entry
            + nested_entries
            + '  },\n}\n',
            encoding="utf-8",
        )

    def build_root_graph(
        root: Path,
        *,
        locks: tuple[str, ...] = ("package-lock.json", "bun.lock"),
        manifest_spec: str = EXPECTED_ROOT_OPENCODE_VERSION,
        omo_spec: str = OMO_VERSION,
    ) -> None:
        """Root package.json + selected locks + installed root manifests."""
        shutil.rmtree(root, ignore_errors=True)
        root.mkdir(parents=True, exist_ok=True)
        (root / "package.json").write_text(json.dumps({
            "dependencies": {
                **{package: manifest_spec for package in OPENCODE_PACKAGES},
                "oh-my-opencode-slim": omo_spec,
            },
        }), encoding="utf-8")
        if "package-lock.json" in locks:
            (root / "package-lock.json").write_text(json.dumps({
                "lockfileVersion": 3,
                "packages": {
                    **{
                        f"node_modules/{package}": {
                            "version": EXPECTED_ROOT_OPENCODE_VERSION,
                        }
                        for package in OPENCODE_PACKAGES
                    },
                    "node_modules/oh-my-opencode-slim": {
                        "version": OMO_VERSION,
                    },
                    **{
                        f"node_modules/oh-my-opencode-slim/node_modules/{package}": {
                            "version": EXPECTED_NESTED_OPENCODE_VERSION,
                        }
                        for package in OPENCODE_PACKAGES
                    },
                },
            }), encoding="utf-8")
        if "bun.lock" in locks:
            build_bun_lock(root / "bun.lock")
        for package in OPENCODE_PACKAGES:
            manifest = root / "node_modules" / package / "package.json"
            manifest.parent.mkdir(parents=True, exist_ok=True)
            manifest.write_text(json.dumps(
                {"version": EXPECTED_ROOT_OPENCODE_VERSION}
            ), encoding="utf-8")
        omo_manifest = root / "node_modules" / "oh-my-opencode-slim" / "package.json"
        omo_manifest.parent.mkdir(parents=True, exist_ok=True)
        omo_manifest.write_text(json.dumps({"version": OMO_VERSION}), encoding="utf-8")

    def build_active_cache(
        cache: Path,
        *,
        omo_version: str = OMO_VERSION,
        manifest_version: str | None = None,
        nested_version: str = EXPECTED_NESTED_OPENCODE_VERSION,
        nested_pin: str = EXPECTED_NESTED_OPENCODE_VERSION,
        entrypoint: bool = True,
        old_versions: tuple[str, ...] = (),
    ) -> None:
        """Active OMO runtime cache (+ optional older rollback directories)."""
        shutil.rmtree(cache, ignore_errors=True)
        for old in old_versions:
            (cache / f"oh-my-opencode-slim@{old}").mkdir(parents=True)
        omo_root = (
            cache / f"oh-my-opencode-slim@{omo_version}"
            / "node_modules" / "oh-my-opencode-slim"
        )
        omo_root.mkdir(parents=True, exist_ok=True)
        (omo_root / "package.json").write_text(json.dumps({
            "version": manifest_version or omo_version,
            "dependencies": {
                package: nested_pin for package in OPENCODE_PACKAGES
            },
        }), encoding="utf-8")
        if entrypoint:
            (omo_root / "dist").mkdir()
            (omo_root / "dist" / "index.js").write_text("// entry\n", encoding="utf-8")
        for package in OPENCODE_PACKAGES:
            nested = (
                cache / f"oh-my-opencode-slim@{omo_version}"
                / "node_modules" / package / "package.json"
            )
            nested.parent.mkdir(parents=True, exist_ok=True)
            nested.write_text(json.dumps(
                {"version": nested_version}
            ), encoding="utf-8")

    def runtime_errors_warnings(
        root: Path, cache, *, required: bool = False
    ) -> tuple[int, int]:
        with contextlib.redirect_stdout(io.StringIO()):
            return check_package_runtime(
                root, cache, require_runtime_cache=required,
            )

    with tempfile.TemporaryDirectory(prefix="package-runtime-self-test-") as tmp:
        tmp_root = Path(tmp)
        # Source/repository layout: no manifests/locks → must pass untouched.
        repo_root = tmp_root / "repo-config"
        repo_root.mkdir()
        repo_errors, repo_warnings = runtime_errors_warnings(repo_root, None)
        assert repo_errors == 0 and repo_warnings == 0, (
            "lock-free source layout was rejected"
        )

        install_root = tmp_root / "installed"
        cache_root = tmp_root / "cache"

        # Positive layouts: npm-only, bun-only, both locks.
        for label, locks in (
            ("npm-only", ("package-lock.json",)),
            ("bun-only", ("bun.lock",)),
            ("both-locks", ("package-lock.json", "bun.lock")),
        ):
            build_root_graph(install_root, locks=locks)
            build_active_cache(cache_root)
            errors, warnings = runtime_errors_warnings(install_root, cache_root)
            assert errors == 0, f"valid {label} installed layout was rejected"

        # Older version cache directories coexist (normal rollback state).
        build_root_graph(install_root)
        build_active_cache(cache_root, old_versions=(PREVIOUS_OMO_VERSION, "9.9.9"))
        errors, warnings = runtime_errors_warnings(install_root, cache_root)
        assert errors == 0 and warnings == 0, (
            "older cache directories were not ignored"
        )

        # Cache absence/unknown: warning by default, CRITICAL when required.
        build_root_graph(install_root)
        shutil.rmtree(cache_root, ignore_errors=True)
        cache_root.mkdir()
        errors, warnings = runtime_errors_warnings(install_root, cache_root)
        assert errors == 0 and warnings > 0, (
            "missing active cache was not a non-blocking finding by default"
        )
        errors, _ = runtime_errors_warnings(install_root, cache_root, required=True)
        assert errors > 0, "missing active cache was not CRITICAL when required"
        errors, warnings = runtime_errors_warnings(install_root, None)
        assert errors == 0 and warnings > 0, (
            "unknown cache root was not a non-blocking finding by default"
        )
        errors, _ = runtime_errors_warnings(install_root, None, required=True)
        assert errors > 0, "unknown cache root was not CRITICAL when required"

        def mutate_json(path: Path, transform) -> None:
            data = json.loads(path.read_text(encoding="utf-8"))
            transform(data)
            path.write_text(json.dumps(data), encoding="utf-8")

        omo_cache_root = (
            cache_root / f"oh-my-opencode-slim@{OMO_VERSION}" / "node_modules"
        )
        package_mutations = {
            "root manifest plugin drift": lambda: mutate_json(
                install_root / "package.json",
                lambda data: data["dependencies"].update(
                    {"@opencode-ai/plugin": "1.18.15"}
                ),
            ),
            "root manifest caret range": lambda: mutate_json(
                install_root / "package.json",
                lambda data: data["dependencies"].update(
                    {package: f"^{EXPECTED_ROOT_OPENCODE_VERSION}"
                     for package in OPENCODE_PACKAGES}
                ),
            ),
            "root manifest sdk missing": lambda: mutate_json(
                install_root / "package.json",
                lambda data: data["dependencies"].pop("@opencode-ai/sdk"),
            ),
            "root manifest omo drift": lambda: mutate_json(
                install_root / "package.json",
                lambda data: data["dependencies"].update(
                    {"oh-my-opencode-slim": PREVIOUS_OMO_VERSION}
                ),
            ),
            "root manifest omo missing": lambda: mutate_json(
                install_root / "package.json",
                lambda data: data["dependencies"].pop("oh-my-opencode-slim"),
            ),
            "no supported lock": lambda: (
                (install_root / "package-lock.json").unlink(),
                (install_root / "bun.lock").unlink(),
            ),
            "package-lock stale resolution": lambda: mutate_json(
                install_root / "package-lock.json",
                lambda data: data["packages"][
                    "node_modules/@opencode-ai/plugin"
                ].update(version="1.18.15"),
            ),
            "package-lock stale omo resolution": lambda: mutate_json(
                install_root / "package-lock.json",
                lambda data: data["packages"][
                    "node_modules/oh-my-opencode-slim"
                ].update(version=PREVIOUS_OMO_VERSION),
            ),
            "package-lock omo resolution missing": lambda: mutate_json(
                install_root / "package-lock.json",
                lambda data: data["packages"].pop(
                    "node_modules/oh-my-opencode-slim"
                ),
            ),
            "package-lock stale nested plugin resolution": lambda: mutate_json(
                install_root / "package-lock.json",
                lambda data: data["packages"][
                    "node_modules/oh-my-opencode-slim/node_modules/@opencode-ai/plugin"
                ].update(version="1.18.12"),
            ),
            "package-lock nested sdk resolution missing": lambda: mutate_json(
                install_root / "package-lock.json",
                lambda data: data["packages"].pop(
                    "node_modules/oh-my-opencode-slim/node_modules/@opencode-ai/sdk"
                ),
            ),
            "bun.lock stale root resolution": lambda: build_bun_lock(
                install_root / "bun.lock", root_version="1.18.15",
            ),
            "bun.lock stale bare omo resolution": lambda: build_bun_lock(
                install_root / "bun.lock", omo_version=PREVIOUS_OMO_VERSION,
            ),
            "bun.lock bare omo resolution missing": lambda: build_bun_lock(
                install_root / "bun.lock", include_omo=False,
            ),
            "bun.lock stale nested resolution": lambda: build_bun_lock(
                install_root / "bun.lock", nested_version="1.18.12",
            ),
            "bun.lock nested resolution missing": lambda: build_bun_lock(
                install_root / "bun.lock", include_nested=False,
            ),
            "installed root plugin manifest drift": lambda: mutate_json(
                install_root / "node_modules/@opencode-ai/plugin/package.json",
                lambda data: data.update(version="1.18.15"),
            ),
            "installed root sdk manifest missing": lambda: (
                install_root / "node_modules/@opencode-ai/sdk/package.json"
            ).unlink(),
            "installed root omo manifest drift": lambda: mutate_json(
                install_root / "node_modules/oh-my-opencode-slim/package.json",
                lambda data: data.update(version=PREVIOUS_OMO_VERSION),
            ),
            "installed root omo manifest missing": lambda: (
                install_root / "node_modules/oh-my-opencode-slim/package.json"
            ).unlink(),
            "omo runtime manifest drift": lambda: build_active_cache(
                cache_root, manifest_version=PREVIOUS_OMO_VERSION,
            ),
            "omo nested dependency pin drift": lambda: build_active_cache(
                cache_root, nested_pin="^1.3.17",
            ),
            "nested plugin manifest drift": lambda: build_active_cache(
                cache_root, nested_version="1.18.12",
            ),
            "nested sdk manifest missing": lambda: (
                omo_cache_root / "@opencode-ai/sdk/package.json"
            ).unlink(),
            "omo entrypoint missing": lambda: build_active_cache(
                cache_root, entrypoint=False,
            ),
        }
        for mutation_name, apply_mutation in package_mutations.items():
            build_root_graph(install_root)
            build_active_cache(cache_root)
            apply_mutation()
            mutation_errors, _ = runtime_errors_warnings(
                install_root, cache_root, required=True,
            )
            assert mutation_errors > 0, (
                f"package/runtime mutation was accepted: {mutation_name}"
            )

        # Corrupt active cache stays CRITICAL even when not required.
        build_root_graph(install_root)
        build_active_cache(cache_root, manifest_version=PREVIOUS_OMO_VERSION)
        mutation_errors, _ = runtime_errors_warnings(install_root, cache_root)
        assert mutation_errors > 0, (
            "corrupt active cache was downgraded without --require-runtime-cache"
        )

    # Cache discovery output parsing (hermetic; no subprocess in fixtures).
    realistic_paths = (
        "home       /home/user\n"
        "data       /home/user/.local/share/opencode\n"
        "bin        /home/user/.cache/opencode/bin\n"
        "cache      /home/user/.cache/opencode\n"
        "config     /home/user/.config/opencode\n"
        "state      /home/user/.local/state/opencode\n"
        "tmp        /tmp/opencode\n"
    )
    discovered = parse_debug_paths_cache(realistic_paths)
    assert discovered == Path("/home/user/.cache/opencode/packages"), (
        f"valid debug paths output was misparsed: {discovered}"
    )
    assert parse_debug_paths_cache("") is None, "empty output yielded a cache root"
    assert parse_debug_paths_cache("no cache here\n") is None, (
        "missing cache line yielded a cache root"
    )
    assert parse_debug_paths_cache(
        "cache /one\ncache /two\n"
    ) is None, "ambiguous cache lines yielded a cache root"

    # Malformed presets shapes: clean CRITICAL, never a traceback.
    malformed_preset_values = {
        "list": ["balanced"],
        "string": "balanced",
        "null": None,
    }
    for shape_name, shape_value in malformed_preset_values.items():
        malformed_slim = copy.deepcopy(public_slim)
        malformed_slim["presets"] = shape_value
        shape_errors = 0
        for check_fn in (
            check_omo_contract,
            check_referential_integrity,
        ):
            with contextlib.redirect_stdout(io.StringIO()):
                fn_errors, _ = check_fn(public_core, malformed_slim)
            shape_errors += fn_errors
        for check_fn in (
            check_kimi_profile,
            check_qwen_profile,
            check_glm_alibaba_profile,
            check_openai_fast_parity,
        ):
            with contextlib.redirect_stdout(io.StringIO()):
                fn_errors, _ = check_fn(public_core, malformed_slim)
            shape_errors += fn_errors
        assert shape_errors > 0, (
            f"malformed presets ({shape_name}) produced no CRITICAL"
        )

    # EXA_API_KEY gating: absent and blank pass; a present value is CRITICAL
    # and the secret must never be echoed into doctor output.
    exa_sentinel = "EXA_SELF_TEST_SENTINEL-do-not-print"
    absent_errors, _ = check_exa_api_key({})
    assert absent_errors == 0, "absent EXA_API_KEY was rejected"
    blank_errors, _ = check_exa_api_key({"EXA_API_KEY": ""})
    assert blank_errors == 0, "blank EXA_API_KEY was rejected"
    exa_output = io.StringIO()
    with contextlib.redirect_stdout(exa_output):
        present_errors, _ = check_exa_api_key({"EXA_API_KEY": exa_sentinel})
    assert present_errors == 1, "present EXA_API_KEY was not CRITICAL"
    assert exa_sentinel not in exa_output.getvalue(), (
        "EXA_API_KEY value leaked into doctor output"
    )

    print(
        "Self-test passed: absent/partial gating, 19 Fast parity mutations, "
        "16 directional mutations, exact dedupe map, agent/council alias mapping, "
        "stable-first ordering, byte-identical generator output modes, null-variant "
        f"semantics, generator/doctor {OMO_VERSION} constant agreement, "
        f"{len(omo_mutations)} omo {OMO_VERSION} contract mutations, exact "
        f"{EXPECTED_CUSTOM_PROVIDER_COUNT}-provider/"
        f"{EXPECTED_NPM_PROVIDER_MODEL_COUNT}-npm-model cardinality, "
        "default Kimi/Qwen/GLM-Alibaba councils, exact ten-preset public config, "
        f"{len(kimi_mutations)} Kimi negative mutations, "
        f"{len(qwen_mutations)} Qwen negative mutations, "
        f"{len(glm_alibaba_mutations)} GLM-Alibaba negative mutations, "
        "npm-only/bun-only/both-lock layouts, old-cache coexistence, "
        "warning-vs-required cache matrix, debug-paths cache parsing, "
        f"{len(malformed_preset_values)} malformed presets shapes, "
        "EXA_API_KEY absent/blank/present gating with non-disclosure, and "
        f"{len(package_mutations)} package/runtime negative mutations "
        f"(root {EXPECTED_ROOT_OPENCODE_VERSION}, nested "
        f"{EXPECTED_NESTED_OPENCODE_VERSION}, cache {OMO_VERSION})."
    )
    return 0


def _manifest_version(path: Path) -> str | None:
    """Read a package.json version string, or None when unreadable."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    version = data.get("version") if isinstance(data, dict) else None
    return version if isinstance(version, str) else None


def _strip_jsonc(text: str) -> str:
    """Strip // and /* */ comments plus trailing commas from JSONC text.

    Mirrors model-profile.strip_jsonc (double-quoted strings only — bun.lock
    uses no single-quoted or template strings) and additionally removes
    trailing commas, which the bun.lock text format emits liberally.
    """
    comments = re.compile(
        r'"(?:\\.|[^"\\])*"|//.*?$|/\*[\s\S]*?\*/', re.MULTILINE,
    )
    text = comments.sub(
        lambda m: " " if m.group(0).startswith("/") else m.group(0), text,
    )
    trailing = re.compile(r'"(?:\\.|[^"\\])*"|,(?=\s*[}\]])', re.MULTILINE)
    return trailing.sub(
        lambda m: m.group(0) if m.group(0).startswith('"') else "", text,
    )


def _parse_jsonc(path: Path) -> dict | None:
    """Parse a JSONC file (bun.lock); None when unreadable or not an object."""
    try:
        data = json.loads(_strip_jsonc(path.read_text(encoding="utf-8")))
    except (OSError, json.JSONDecodeError):
        return None
    return data if isinstance(data, dict) else None


def _bun_lock_packages(lock_path: Path) -> dict | None:
    """Return the structural bun.lock packages map, or None."""
    data = _parse_jsonc(lock_path)
    packages = data.get("packages") if isinstance(data, dict) else None
    return packages if isinstance(packages, dict) else None


def _bun_lock_entry_version(entry) -> str | None:
    """Version of one bun.lock packages-map entry.

    Entries are arrays whose first element is the ``name@version`` resolution
    string; the @ inside scoped names is preserved via rpartition.
    """
    if isinstance(entry, list) and entry and isinstance(entry[0], str):
        _name, _at, version = entry[0].rpartition("@")
        return version or None
    return None


def parse_debug_paths_cache(stdout: str) -> Path | None:
    """Parse the unique ``cache`` line from `opencode debug paths` output.

    Returns <cache>/packages, or None when the line is absent or ambiguous.
    """
    matches = []
    for line in stdout.splitlines():
        parts = line.split(None, 1)
        if len(parts) == 2 and parts[0] == "cache" and parts[1].strip():
            matches.append(parts[1].strip())
    if len(matches) != 1:
        return None
    return Path(matches[0]) / "packages"


def discover_cache_root() -> Path | None:
    """Resolve the managed package cache via the active opencode executable.

    Runs `opencode debug paths` and parses the unique cache line. Returns
    None on any discovery failure (missing binary, non-zero exit, ambiguous
    output) — callers decide whether unknown is warning or CRITICAL.
    """
    try:
        result = subprocess.run(
            ["opencode", "debug", "paths"],
            capture_output=True,
            text=True,
            timeout=30,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0:
        return None
    return parse_debug_paths_cache(result.stdout)


def check_package_runtime(
    install_root: Path,
    cache_root: Path | None,
    *,
    require_runtime_cache: bool = False,
) -> tuple[int, int]:
    """Layout-aware package/lock/cache verification.

    Source (repository) layouts intentionally ship no package manifests or
    locks and pass without them. Installed/live layouts — detected by any of
    package.json, package-lock.json, bun.lock, or node_modules next to the
    core config — must prove the root graph: exact manifest pins plus
    installed root plugin/SDK manifests at EXPECTED_ROOT_OPENCODE_VERSION,
    and at least one supported lock (package-lock.json or bun.lock), with
    every lock that exists validated. Root plugin/SDK and the intentionally
    different nested OMO graph are never equated.

    Runtime cache: unrelated older version directories are normal rollback
    state and are ignored. An absent/unknown active OMO_VERSION cache is a
    non-blocking finding unless require_runtime_cache is set; a present but
    corrupt active cache is always CRITICAL. File reads only, except the
    caller-supplied cache discovery.
    """
    errors = warnings = 0

    def require(label: str, predicate: bool, detail: str) -> None:
        nonlocal errors, warnings
        errors, warnings = check(
            "CRITICAL", label, predicate, detail, errors, warnings
        )

    def expect_cache(label: str, predicate: bool, detail: str) -> None:
        """CRITICAL when the runtime cache is required, HIGH otherwise."""
        nonlocal errors, warnings
        severity = "CRITICAL" if require_runtime_cache else "HIGH"
        errors, warnings = check(
            severity, label, predicate, detail, errors, warnings
        )

    markers = ("package.json", "package-lock.json", "bun.lock", "node_modules")
    installed = any((install_root / marker).exists() for marker in markers)
    if not installed:
        return errors, warnings

    manifest_path = install_root / "package.json"
    require(
        "installed root package.json present",
        manifest_path.is_file(),
        f"installed layout detected but {manifest_path} is missing",
    )
    root_manifest: dict = {}
    if manifest_path.is_file():
        try:
            root_manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            root_manifest = {}
        require(
            "installed root package.json parses",
            bool(root_manifest),
            f"cannot parse {manifest_path}",
        )
    root_deps = {
        **(root_manifest.get("dependencies") or {}),
        **(root_manifest.get("devDependencies") or {}),
    }
    for package in OPENCODE_PACKAGES:
        require(
            f"root manifest pins {package}@{EXPECTED_ROOT_OPENCODE_VERSION} exactly",
            root_deps.get(package) == EXPECTED_ROOT_OPENCODE_VERSION,
            f"expected exact {EXPECTED_ROOT_OPENCODE_VERSION} (caret/range "
            f"specs are rejected); got {root_deps.get(package)!r}",
        )
    require(
        f"root manifest pins oh-my-opencode-slim@{OMO_VERSION} exactly",
        root_deps.get("oh-my-opencode-slim") == OMO_VERSION,
        f"expected exact {OMO_VERSION} (caret/range specs are rejected); "
        f"got {root_deps.get('oh-my-opencode-slim')!r}",
    )

    package_lock_path = install_root / "package-lock.json"
    bun_lock_path = install_root / "bun.lock"
    has_package_lock = package_lock_path.is_file()
    has_bun_lock = bun_lock_path.is_file()
    require(
        "at least one supported lock (package-lock.json or bun.lock)",
        has_package_lock or has_bun_lock,
        "a fresh one-PM install produces exactly one lock; neither exists",
    )
    if has_package_lock:
        try:
            package_lock = json.loads(package_lock_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            package_lock = {}
        lock_packages = (
            package_lock.get("packages", {})
            if isinstance(package_lock, dict) else {}
        )
        for package in OPENCODE_PACKAGES:
            entry = (
                lock_packages.get(f"node_modules/{package}", {})
                if isinstance(lock_packages, dict) else {}
            )
            require(
                f"package-lock resolves {package}@{EXPECTED_ROOT_OPENCODE_VERSION}",
                isinstance(entry, dict)
                and entry.get("version") == EXPECTED_ROOT_OPENCODE_VERSION,
                f"expected {EXPECTED_ROOT_OPENCODE_VERSION}; "
                f"got {entry.get('version') if isinstance(entry, dict) else None!r}",
            )
        omo_entry = (
            lock_packages.get("node_modules/oh-my-opencode-slim", {})
            if isinstance(lock_packages, dict) else {}
        )
        require(
            f"package-lock resolves oh-my-opencode-slim@{OMO_VERSION}",
            isinstance(omo_entry, dict) and omo_entry.get("version") == OMO_VERSION,
            f"expected {OMO_VERSION}; "
            f"got {omo_entry.get('version') if isinstance(omo_entry, dict) else None!r}",
        )
        # The OMO-managed nested plugin/SDK graph is an independent contract
        # (1.18.13) — never assert it equals the root 1.18.16 graph.
        for package in OPENCODE_PACKAGES:
            nested_entry = (
                lock_packages.get(
                    f"node_modules/oh-my-opencode-slim/node_modules/{package}", {}
                )
                if isinstance(lock_packages, dict) else {}
            )
            require(
                f"package-lock resolves nested {package}"
                f"@{EXPECTED_NESTED_OPENCODE_VERSION}",
                isinstance(nested_entry, dict)
                and nested_entry.get("version") == EXPECTED_NESTED_OPENCODE_VERSION,
                f"expected nested {EXPECTED_NESTED_OPENCODE_VERSION} under "
                f"oh-my-opencode-slim; got "
                f"{nested_entry.get('version') if isinstance(nested_entry, dict) else None!r}",
            )

    if has_bun_lock:
        bun_packages = _bun_lock_packages(bun_lock_path)
        require(
            "bun.lock parses as JSONC with a packages map",
            bun_packages is not None,
            f"cannot structurally parse {bun_lock_path}",
        )
        if bun_packages is not None:
            omo_bare = bun_packages.get("oh-my-opencode-slim")
            require(
                f"bun.lock bare root entry oh-my-opencode-slim@{OMO_VERSION}",
                _bun_lock_entry_version(omo_bare) == OMO_VERSION,
                f"expected root resolution oh-my-opencode-slim@{OMO_VERSION}; "
                f"got {_bun_lock_entry_version(omo_bare)!r}",
            )
            for package in OPENCODE_PACKAGES:
                bare = bun_packages.get(package)
                require(
                    f"bun.lock bare root entry {package}@{EXPECTED_ROOT_OPENCODE_VERSION}",
                    _bun_lock_entry_version(bare) == EXPECTED_ROOT_OPENCODE_VERSION,
                    f"expected root resolution {package}@{EXPECTED_ROOT_OPENCODE_VERSION}; "
                    f"got {_bun_lock_entry_version(bare)!r}",
                )
                nested = bun_packages.get(f"oh-my-opencode-slim/{package}")
                require(
                    f"bun.lock nested entry oh-my-opencode-slim/{package}"
                    f"@{EXPECTED_NESTED_OPENCODE_VERSION}",
                    _bun_lock_entry_version(nested) == EXPECTED_NESTED_OPENCODE_VERSION,
                    "OMO 2.2.11 pins its plugin/SDK exactly, so the lock must "
                    f"record a nested resolution at {EXPECTED_NESTED_OPENCODE_VERSION}; "
                    f"got {_bun_lock_entry_version(nested)!r}",
                )

    for package in OPENCODE_PACKAGES:
        installed_manifest = (
            install_root / "node_modules" / package / "package.json"
        )
        require(
            f"installed root {package} manifest is {EXPECTED_ROOT_OPENCODE_VERSION}",
            _manifest_version(installed_manifest) == EXPECTED_ROOT_OPENCODE_VERSION,
            f"expected {EXPECTED_ROOT_OPENCODE_VERSION}; got "
            f"{_manifest_version(installed_manifest)!r} at {installed_manifest}",
        )
    installed_omo_manifest = (
        install_root / "node_modules" / "oh-my-opencode-slim" / "package.json"
    )
    require(
        f"installed root oh-my-opencode-slim manifest is {OMO_VERSION}",
        _manifest_version(installed_omo_manifest) == OMO_VERSION,
        f"expected {OMO_VERSION}; got "
        f"{_manifest_version(installed_omo_manifest)!r} at {installed_omo_manifest}",
    )

    # ── OpenCode-managed runtime cache ──
    expected_cache = f"oh-my-opencode-slim@{OMO_VERSION}"
    if cache_root is None:
        expect_cache(
            "omo-slim runtime cache root discovered",
            False,
            "cache discovery via `opencode debug paths` failed; pass "
            "--cache-root explicitly or accept unknown runtime state",
        )
        return errors, warnings
    active_dir = cache_root / expected_cache
    if not active_dir.is_dir():
        present = sorted(
            entry.name
            for entry in cache_root.glob("oh-my-opencode-slim@*")
            if entry.is_dir()
        ) if cache_root.is_dir() else []
        expect_cache(
            "active omo-slim runtime cache resolved",
            False,
            f"{active_dir} is absent (found {present}); older version "
            "directories are normal rollback state — force host resolution "
            "or accept unknown runtime state",
        )
        return errors, warnings

    # Active cache exists — corrupt state is always CRITICAL.
    omo_root = active_dir / "node_modules" / "oh-my-opencode-slim"
    omo_manifest_path = omo_root / "package.json"
    require(
        "resolved omo-slim runtime manifest is exact",
        _manifest_version(omo_manifest_path) == OMO_VERSION,
        f"expected {OMO_VERSION}; got "
        f"{_manifest_version(omo_manifest_path)!r} at {omo_manifest_path}",
    )
    require(
        "omo-slim runtime entrypoint present",
        (omo_root / "dist" / "index.js").is_file(),
        f"expected dist/index.js under {omo_root}",
    )
    omo_manifest: dict = {}
    if omo_manifest_path.is_file():
        try:
            omo_manifest = json.loads(
                omo_manifest_path.read_text(encoding="utf-8")
            )
        except json.JSONDecodeError:
            omo_manifest = {}
    omo_deps = (
        omo_manifest.get("dependencies", {})
        if isinstance(omo_manifest, dict) else {}
    )
    for package in OPENCODE_PACKAGES:
        require(
            f"omo-slim package pins nested {package}@{EXPECTED_NESTED_OPENCODE_VERSION}",
            isinstance(omo_deps, dict)
            and omo_deps.get(package) == EXPECTED_NESTED_OPENCODE_VERSION,
            f"expected exact {EXPECTED_NESTED_OPENCODE_VERSION}; "
            f"got {omo_deps.get(package) if isinstance(omo_deps, dict) else None!r}",
        )
        nested_manifest = (
            active_dir / "node_modules" / package / "package.json"
        )
        require(
            f"nested {package} manifest is {EXPECTED_NESTED_OPENCODE_VERSION}",
            _manifest_version(nested_manifest) == EXPECTED_NESTED_OPENCODE_VERSION,
            f"expected {EXPECTED_NESTED_OPENCODE_VERSION}; got "
            f"{_manifest_version(nested_manifest)!r} at {nested_manifest}",
        )
    return errors, warnings


def check_api_keys(core: dict, auth_path: str) -> tuple[int, int]:
    """C4: auth.json has a key for every npm-overridden provider."""
    errors = warnings = 0

    try:
        auth = load_json(auth_path)
    except (FileNotFoundError, json.JSONDecodeError):
        print(f"  {YELLOW}⚠{RESET} [HIGH] Auth config missing: {auth_path}")
        return errors, warnings + 1

    for pn, pv in core.get("provider", {}).items():
        if "npm" not in pv:
            continue  # native SDK providers use env vars
        # Direct key match (OpenCode stores keys by provider ID)
        if pn in auth and auth[pn]:
            continue
        errors, warnings = check(
            "HIGH",
            f"Missing API key for provider '{pn}'",
            False,
            f"not found in {auth_path}",
            errors, warnings,
        )

    return errors, warnings


def check_zombie_config(slim: dict) -> tuple[int, int]:
    """C5: zombie config — dead temperature fields, deprecated master key."""
    errors = warnings = 0

    # Council temperature (Zod strips it — structurally dead)
    for preset_name, preset in slim.get("council", {}).get("presets", {}).items():
        for role, cfg in preset.items():
            if isinstance(cfg, dict) and "temperature" in cfg:
                errors, warnings = check(
                    "WARNING",
                    f"Zombie config: council.{preset_name}.{role}.temperature",
                    False,
                    "Zod strips temperature from councillor config",
                    errors, warnings,
                )

    # Deprecated master key
    if "master" in slim.get("council", {}):
        errors, warnings = check(
            "WARNING",
            "Zombie config: council.master key",
            False,
            "deprecated — Zod skips it silently",
            errors, warnings,
        )

    return errors, warnings


def check_output_cap() -> tuple[int, int]:
    """Bonus: OPENCODE_EXPERIMENTAL_OUTPUT_TOKEN_MAX is set above 32K."""
    errors = warnings = 0
    cap_str = os.environ.get("OPENCODE_EXPERIMENTAL_OUTPUT_TOKEN_MAX", "")
    if not cap_str:
        return check(
            "HIGH",
            "OPENCODE_EXPERIMENTAL_OUTPUT_TOKEN_MAX is unset",
            False,
            "defaults to 32K — 19/21 models capped below their limits",
            errors, warnings,
        )
    cap = int(cap_str)
    if cap <= 32000:
        return check(
            "HIGH",
            f"OPENCODE_EXPERIMENTAL_OUTPUT_TOKEN_MAX={cap} (≤32K)",
            False,
            "19/21 models have output limits above 32K",
            errors, warnings,
        )
    return errors, warnings


def check_exa_api_key(env: dict | None = None) -> tuple[int, int]:
    """C6: keyless hosted Exa — EXA_API_KEY must be absent or blank.

    OpenCode 1.18.16's built-in hosted Exa websearch needs no API key, but
    honors a non-empty EXA_API_KEY by appending it to the hosted Exa MCP URL
    as ?exaApiKey=<key>; keyless hosted mode therefore requires the variable
    to be unset. Pure check over the environment: the value is never printed.
    Runs unconditionally, including config-only (--skip-auth-check
    --skip-package-check) runs.
    """
    errors = warnings = 0
    value = (os.environ if env is None else env).get("EXA_API_KEY", "")
    return check(
        "CRITICAL",
        "EXA_API_KEY is set (breaks keyless hosted Exa)",
        value == "",
        "OpenCode appends a non-empty value to the Exa MCP URL as "
        "?exaApiKey=<key>; run 'unset EXA_API_KEY' (the oc launcher unsets "
        "it automatically)",
        errors, warnings,
    )


# ── main ────────────────────────────────────────────────────────────────

def main() -> int:
    parser = argparse.ArgumentParser(
        description="OpenCode model configuration doctor",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="Exit 0 = all clear (warnings okay), 1 = errors found.",
    )
    parser.add_argument(
        "--core-config",
        default=os.path.expanduser("~/.config/opencode/opencode.json"),
        help="Path to opencode.json (core model definitions)",
    )
    parser.add_argument(
        "--slim-config",
        default=os.path.expanduser("~/.config/opencode/oh-my-opencode-slim.json"),
        help="Path to oh-my-opencode-slim.json (plugin preset config)",
    )
    parser.add_argument(
        "--tui-config",
        help="Path to tui.json; defaults to the core config's sibling when present",
    )
    parser.add_argument(
        "--auth-config",
        default=os.path.expanduser("~/.local/share/opencode/auth.json"),
        help="Path to auth.json (API keys)",
    )
    parser.add_argument(
        "--skip-auth-check",
        action="store_true",
        help="Skip the auth.json API-key check (narrow config-only preflight use)",
    )
    parser.add_argument(
        "--skip-package-check",
        action="store_true",
        help="Skip installed-layout package/lock/cache checks (config-only preflight)",
    )
    parser.add_argument(
        "--require-runtime-cache",
        action="store_true",
        help="Make an absent/unknown active omo-slim runtime cache CRITICAL",
    )
    parser.add_argument(
        "--cache-root",
        help="OpenCode managed package cache directory (…/packages); "
        "when omitted, discovered from `opencode debug paths`",
    )
    parser.add_argument(
        "--quiet", action="store_true",
        help="Suppress output; exit code only",
    )
    parser.add_argument(
        "--self-test", action="store_true",
        help="Run focused model-reference, OpenAI Fast, Kimi, and Qwen checks",
    )
    parser.add_argument(
        "--expected-default",
        help="Require this top-level and council default preset",
    )
    parser.add_argument(
        "--baseline-manifest",
        help="Immutable Phase 1 baseline manifest for unchanged-object checks",
    )
    parser.add_argument(
        "--baseline-target", choices=("live", "public"),
        help="Manifest section to compare (required with --baseline-manifest)",
    )
    parser.add_argument(
        "--require-openai-fast", action="store_true",
        help="Fail when all OpenAI Fast provider and preset surfaces are absent",
    )
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    # Suppress all output in quiet mode
    if args.quiet:
        sys.stdout = open(os.devnull, "w")

    total_errors = 0
    total_warnings = 0

    try:
        core = load_json(args.core_config)
        slim = load_json(args.slim_config)
        inferred_tui = Path(args.core_config).expanduser().with_name("tui.json")
        tui_path = Path(args.tui_config).expanduser() if args.tui_config else inferred_tui
        tui = load_json(str(tui_path)) if args.tui_config or tui_path.is_file() else None
        baseline = None
        if args.baseline_manifest:
            if not args.baseline_target:
                parser.error("--baseline-target is required with --baseline-manifest")
            baseline = load_json(args.baseline_manifest)[args.baseline_target]
    except Exception as e:
        print(f"  {RED}✗{RESET} [CRITICAL] Cannot load configs: {e}")
        return 1

    print(f"{BOLD}Model config doctor{RESET}")
    print(f"  {DIM}core:  {args.core_config}{RESET}")
    print(f"  {DIM}slim:  {args.slim_config}{RESET}")
    if tui is not None:
        print(f"  {DIM}tui:   {tui_path}{RESET}")
    print()

    # ── omo-slim 2.2.11 contract ──
    e, w = check_omo_contract(core, slim, tui)
    total_errors += e
    total_warnings += w

    # ── C1: temperature ──
    e, w = check_temperature(core)
    total_errors += e
    total_warnings += w

    # ── C2: reasoning ──
    e, w = check_reasoning(core)
    total_errors += e
    total_warnings += w

    # ── C3: referential integrity ──
    e, w = check_referential_integrity(core, slim)
    total_errors += e
    total_warnings += w

    # ── OpenAI Fast strict parity ──
    e, w = check_openai_fast_parity(
        core,
        slim,
        expected_default=args.expected_default,
        baseline=baseline,
        require_fast=args.require_openai_fast,
    )
    total_errors += e
    total_warnings += w

    # ── Kimi K3 exact preset and alias contract ──
    e, w = check_kimi_profile(
        core,
        slim,
        expected_default=args.expected_default,
    )
    total_errors += e
    total_warnings += w

    # ── Built-in Qwen exact preset and Kimi structural parity ──
    e, w = check_qwen_profile(
        core,
        slim,
        expected_default=args.expected_default,
    )
    total_errors += e
    total_warnings += w

    # ── Built-in GLM-Alibaba exact preset (GLM-5.2 via Alibaba Token Plan) ──
    e, w = check_glm_alibaba_profile(
        core,
        slim,
        expected_default=args.expected_default,
    )
    total_errors += e
    total_warnings += w

    # ── C4: API keys ──
    if not args.skip_auth_check:
        e, w = check_api_keys(core, args.auth_config)
        total_errors += e
        total_warnings += w

    # ── C5: zombie config ──
    e, w = check_zombie_config(slim)
    total_errors += e
    total_warnings += w

    # ── Bonus: output cap ──
    e, w = check_output_cap()
    total_errors += e
    total_warnings += w

    # ── C6: keyless hosted Exa (unconditional, incl. config-only runs) ──
    e, w = check_exa_api_key()
    total_errors += e
    total_warnings += w

    # ── Installed-layout package/lock/cache graph ──
    if not args.skip_package_check:
        install_root = Path(args.core_config).expanduser().parent
        if args.cache_root:
            cache_root: Path | None = Path(args.cache_root).expanduser()
        else:
            cache_root = discover_cache_root()
        e, w = check_package_runtime(
            install_root,
            cache_root,
            require_runtime_cache=args.require_runtime_cache,
        )
        total_errors += e
        total_warnings += w

    # ── summary ──
    total_models = sum(
        len(pv["models"]) if isinstance(pv.get("models"), dict) else 0
        for pv in core.get("provider", {}).values()
    )
    print()
    if total_errors == 0 and total_warnings == 0:
        print(f"  {GREEN}✓{RESET} All {total_models} models validated — no issues.")
        return 0
    elif total_errors == 0:
        print(
            f"  {GREEN}✓{RESET} {total_models} models checked, "
            f"{total_warnings} warning(s) need attention."
        )
        return 0
    else:
        print(
            f"  {RED}✗{RESET} {total_models} models checked: "
            f"{total_errors} error(s) — must fix."
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
