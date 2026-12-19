"""Validate the numeric contract attached to a generated editable control."""

from decimal import Decimal, localcontext
from fractions import Fraction
import sys

from command_metadata import CommandMetadataError, swift_string

PERCENT_MEANINGS = {
    "relativeScale": {"factor", "percentage"},
    "cappedScale": {"factor", "percentage"},
    "coefficientOverride": {"factor", "percentage"},
    "absoluteProbability": {"percentage"},
    "addedPoints": {"percentage"},
}
UNITS = PERCENT_MEANINGS | {"count": {"count"}, "time": {"seconds"}, "rate": {"perSecond"}}


def reject(identity, rule, expected, actual):
    raise CommandMetadataError(f"{identity}: {rule}; expected {expected}, got {actual!r}.")


def decimal(identity, name, value):
    if type(value) not in (float, int) or not -sys.float_info.max <= value <= sys.float_info.max:
        reject(identity, name, "a finite number", value)
    return Decimal(str(value))


def swift_decimal(value):
    # Swift's floating-point literals do not preserve an arbitrary decimal step.
    if value == value.to_integral_value() and -(2**63) <= value < 2**63:
        return str(int(value))
    return f'Decimal(string: {swift_string(format(value, "f"))}, locale: Locale(identifier: "en_US_POSIX"))!'


def render_numeric_control(item, swift_type, *, worker):
    """Validate both projections; only the Host needs the UI descriptor."""
    identity = item["id"]
    contract = item.get("numeric")
    fields = {
        "meaning",
        "basis",
        "unit",
        "step",
        "neutral",
        "clear",
        "toggleId",
        "storageUnit",
        "precision",
        "rounding",
        "lock",
    }
    if not isinstance(contract, dict) or contract.keys() != fields:
        reject(identity, "explicit numeric declaration", ", ".join(sorted(fields)), contract)
    meaning, unit, basis = (contract[key] for key in ("meaning", "unit", "basis"))
    if not isinstance(meaning, str) or meaning not in UNITS:
        reject(identity, "numeric meaning", ", ".join(sorted(UNITS)), meaning)
    if not isinstance(unit, str) or unit not in UNITS[meaning]:
        reject(identity, "encoded unit", " or ".join(sorted(UNITS[meaning])), unit)
    # These generated setters persist the command value unchanged. A different
    # storage unit requires a module adapter, never an inferred conversion.
    for key, expected in (
        ("storageUnit", unit),
        ("precision", "integer" if swift_type == "Int" else "roundTrip"),
        ("rounding", "reject"),
        ("lock", "unsupported"),
    ):
        if contract[key] != expected:
            reject(identity, key, expected, contract[key])
    if not isinstance(basis, str) or not basis.strip():
        reject(identity, "numeric basis", "a nonempty basis", basis)
    if meaning == "count" and swift_type != "Int":
        reject(identity, "encoded type for a count", "Int", swift_type)
    if (toggle_id := contract["toggleId"]) is not None and (not isinstance(toggle_id, str) or not toggle_id):
        reject(identity, "paired toggle ID", "a toggle ID or null", toggle_id)

    with localcontext() as context:
        context.prec = 50
        scale = 100 if unit == "factor" else 1
        lower, upper = (decimal(identity, "encoded bounds", n) * scale for n in item["bounds"])
        default = decimal(identity, "encoded default", item["default"]) * scale
        if meaning == "absoluteProbability" and not 0 <= lower <= upper <= 100:
            reject(identity, "absolute probability range", "0...100 percent", item["bounds"])
        step = None if contract["step"] is None else decimal(identity, "display step", contract["step"])
        if step is not None and step <= 0:
            reject(identity, "display step", "a positive number or null", step)
        if swift_type == "Int" and (step is None or Fraction(step) % scale != 0):
            reject(identity, "integer encoding step", f"a whole multiple of {scale}", step)

        neutral = contract["neutral"]
        if neutral is not None:
            neutral = decimal(identity, "display neutral", neutral)
            if not lower <= neutral <= upper:
                reject(identity, "display neutral", f"{lower}...{upper}", neutral)
        if meaning == "relativeScale" and neutral != 100:
            reject(identity, "relative scale neutral", "100 percent", neutral)
        if step is not None:
            for name, value in (("upper bound", upper), ("default", default), ("neutral", neutral)):
                if value is not None and (Fraction(value) - Fraction(lower)) % Fraction(step) != 0:
                    reject(identity, f"{name} step", f"{lower} + whole multiples of {step}", value)

        clear = contract["clear"]
        if clear not in ("reject", "neutral") or (clear == "neutral" and neutral is None):
            reject(identity, "clear behavior", "reject or a declared neutral value", clear)
        if meaning not in PERCENT_MEANINGS:
            return []
        for name, value in (("lower bound", lower), ("upper bound", upper), ("step", step), ("neutral", neutral)):
            # Foundation Decimal's exponent is limited; generated literals must be representable.
            if value is not None and value != 0:
                digits = value.normalize().as_tuple()
                if len(digits.digits) > 38 or not -128 <= digits.exponent <= 165 - len(digits.digits):
                    reject(identity, f"display {name} precision", "a representable Decimal", value)
        if worker:
            return []
        toggle_arg = f", toggleID: {swift_string(toggle_id)}" if toggle_id is not None else ""
        step_arg = f", step: {swift_decimal(step)}" if step is not None else ""
        reset_arg = f", reset: {swift_decimal(neutral)}" if clear == "neutral" else ""
        return [
            "        static let percentField = TrainerPercentField(",
            f"            .{meaning}, encodedAs: .{unit}, basis: {swift_string(basis)},",
            f"            percent: {swift_decimal(lower)} ... {swift_decimal(upper)}{step_arg}{reset_arg},",
            f"            binding: .init(valueID: id{toggle_arg}))",
        ]


def check_paired_controls(items):
    """The value and the toggle must name one another, not any toggle that exists."""
    for identity, item in items.items():
        if item["kind"] == "value":
            other_id = item["numeric"]["toggleId"]
            other = items.get(other_id)
            if other_id is not None and (other is None or other.get("valueId") != identity):
                reject(identity, "paired toggle", f"{other_id}.valueId == {identity}", other and other.get("valueId"))
        elif (other_id := item.get("valueId")) is not None:
            if not isinstance(other_id, str):
                reject(identity, "paired numeric ID", "an editable numeric ID", other_id)
            other = items.get(other_id)
            actual = other["numeric"]["toggleId"] if other is not None and other["kind"] == "value" else None
            if actual != identity:
                reject(identity, "paired numeric field", f"{other_id}.toggleId == {identity}", actual)
