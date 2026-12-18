#!/bin/bash

# Dynamically load one pure image as the active theme.
# Hot-applies when CDP is already open (fast).

set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd -P)/common-macos.sh"

IMAGE=""
THEME_NAME=""
FROM_LIBRARY=""
APPLY_NOW="true"
mode="custom"
QUIET="false"
ALLOW_START="true"
APPEARANCE="auto"
SAFE_AREA="auto"
TASK_MODE="auto"
FOCUS_X=""
FOCUS_Y=""
OPERATION_TOKEN=""
OPERATION_PRESENTATION="all"
OPERATION_STATE_OWNER="self"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --file) IMAGE="${2:-}"; shift 2 ;;
    --from-library) FROM_LIBRARY="${2:-}"; shift 2 ;;
    --name) THEME_NAME="${2:-}"; shift 2 ;;
    --appearance) APPEARANCE="${2:-}"; shift 2 ;;
    --safe-area) SAFE_AREA="${2:-}"; shift 2 ;;
    --task-mode) TASK_MODE="${2:-}"; shift 2 ;;
    --focus-x) FOCUS_X="${2:-}"; shift 2 ;;
    --focus-y) FOCUS_Y="${2:-}"; shift 2 ;;
    --no-apply) APPLY_NOW="false"; shift ;;
    --rotation) mode="rotation"; shift ;;
    --quiet) QUIET="true"; shift ;;
    --no-start) ALLOW_START="false"; shift ;;
    --operation-token) OPERATION_TOKEN="${2:-}"; shift 2 ;;
    --operation-presentation) OPERATION_PRESENTATION="${2:-}"; shift 2 ;;
    --operation-state-owner) OPERATION_STATE_OWNER="${2:-}"; shift 2 ;;
    *) fail "Unknown argument: $1" ;;
  esac
done

case "$APPEARANCE" in auto|light|dark) ;; *) fail "Invalid appearance: $APPEARANCE" ;; esac
case "$SAFE_AREA" in auto|left|right|center|none) ;; *) fail "Invalid safe area: $SAFE_AREA" ;; esac
case "$TASK_MODE" in auto|ambient|banner|off) ;; *) fail "Invalid task mode: $TASK_MODE" ;; esac
case "$OPERATION_PRESENTATION" in all|errors-only|none) ;; *) fail "Invalid operation presentation." ;; esac
case "$OPERATION_STATE_OWNER" in self|caller) ;; *) fail "Invalid operation state owner." ;; esac
if [ "$OPERATION_STATE_OWNER" = "caller" ]; then
  operation_token_is_valid "$OPERATION_TOKEN" || fail "Caller-managed operation requires a valid token."
fi

IMAGES_DIR="$STATE_ROOT/images"
THEMES_ROOT="$STATE_ROOT/themes"
if [ "$mode" = "rotation" ]; then
  [ -n "$FROM_LIBRARY" ] || fail "Rotation requires a library image."
  [ ! -L "$STATE_ROOT" ] && [ ! -L "$THEMES_ROOT" ] && [ ! -L "$THEME_DIR" ] || fail "Unsafe rotation path."
  # A private external image library is a read-only source, never a publication target.
  if [ -L "$IMAGES_DIR" ]; then
    IMAGES_DIR="$(cd "$IMAGES_DIR" && pwd -P)"
    home_real="$(cd "$HOME" && pwd -P)"
    [[ "$IMAGES_DIR" = "$home_real/"* && -O "$IMAGES_DIR" ]] || fail "Untrusted image library."
    permissions="$(/usr/bin/stat -f '%Lp' "$IMAGES_DIR")"
    (( (8#$permissions & 022) == 0 )) || fail "Image library must not be writable by other users."
  fi
fi
ensure_state_root
/bin/mkdir -p "$IMAGES_DIR" "$THEMES_ROOT" "$THEME_DIR"

if [ -n "$FROM_LIBRARY" ]; then
  [ "$(/usr/bin/basename "$FROM_LIBRARY")" = "$FROM_LIBRARY" ] \
    || fail "Library image must be a filename, not a path."
  case "$FROM_LIBRARY" in
    *$'\n'*|*$'\r'*|*'|'*|*'"'*|*'\'*) fail "Unsafe library image filename." ;;
  esac
  IMAGE="$IMAGES_DIR/$FROM_LIBRARY"
fi

[ -n "$IMAGE" ] || fail "Pass --file <image> or --from-library <name-in-images-dir>"
[ -f "$IMAGE" ] || fail "Image not found: $IMAGE"

case "$IMAGE" in
  *.png|*.PNG|*.jpg|*.JPG|*.jpeg|*.JPEG|*.webp|*.WEBP|*.heic|*.HEIC|*.tif|*.tiff|*.TIF|*.TIFF) ;;
  *) fail "Unsupported image type: $IMAGE" ;;
esac

SOURCE_BYTES="$(/usr/bin/stat -f '%z' "$IMAGE")"
[ "$SOURCE_BYTES" -le 52428800 ] || fail "Image larger than 50 MB."

if [ -z "$THEME_NAME" ]; then
  base="$(/usr/bin/basename "$IMAGE")"
  THEME_NAME="${base%.*}"
fi
[ -n "$THEME_NAME" ] || THEME_NAME="$(dreamskin_text default_theme_name)"

output_dir="$THEME_DIR"
if [ "$mode" = "rotation" ]; then
  . "$SCRIPT_DIR/theme-switch-lock-macos.sh"
  [ ! -L "$IMAGE" ] || fail "Rotation image cannot be a symbolic link."
  theme_id="wallpaper-rotation"
  THEME_NAME="自动轮播"
  lib_dir="$THEMES_ROOT/$theme_id"
  [ ! -L "$lib_dir" ] || fail "Rotation theme cannot be a symbolic link."
  acquire_theme_switch_lock "$(new_operation_token)"
  rotation_stage=""
  trap '[ -z "$rotation_stage" ] || /bin/rm -rf "$rotation_stage"; release_theme_switch_lock' EXIT
  rotation_stage="$(/usr/bin/mktemp -d "$STATE_ROOT/.rotation-theme.XXXXXX")"
  output_dir="$rotation_stage"
else
  lib_dir="$THEMES_ROOT/img-$(/bin/date '+%Y%m%d%H%M%S')-$$"
  if [ "$APPLY_NOW" != "true" ]; then
    output_dir="$lib_dir"
    /bin/mkdir -p "$output_dir"
  fi
fi

progress() {
  printf '%s\n' "$*" >&2
  [ "$QUIET" = "true" ] || notify_user "$*"
}

progress "$(dreamskin_text loading_image)"

# Fast Node for write-theme (avoid full codesign when possible)
ensure_node_runtime
"$NODE" "$SCRIPT_DIR/image-metadata.mjs" --check "$IMAGE" >/dev/null 2>&1 \
  || fail "Image metadata is invalid or exceeds the 16384px / 50MP safety limit."

# Reject decompression bombs before `sips -Z` rasterizes the full source image.
"$NODE" "$SCRIPT_DIR/check-image-dimensions.mjs" "$IMAGE" \
  || fail "Image dimensions are invalid or exceed the safe pixel budget (max 16384 px per side / 50 megapixels)."

image_name="background.jpg"
temporary="$output_dir/.background.$$.tmp.jpg"
prepared="$output_dir/$image_name"
if [ "$mode" = "custom" ]; then trap '/bin/rm -f "$temporary"' EXIT; fi

# Prefer copying already-JPEG; sips only when needed (large PNG conversion is the slow part)
ext="$(printf '%s' "$IMAGE" | /usr/bin/tr '[:upper:]' '[:lower:]')"
case "$ext" in
  *.jpg|*.jpeg)
    /bin/cp -f "$IMAGE" "$temporary"
    ;;
  *)
    /usr/bin/sips -s format jpeg -s formatOptions 82 -Z 2400 "$IMAGE" --out "$temporary" >/dev/null \
      || fail "Could not convert image. Use PNG/JPEG/HEIC/TIFF/WebP."
    [ -s "$temporary" ] || fail "Converted image is empty."
    ;;
esac
[ -s "$temporary" ] || fail "Prepared image is empty."
PREPARED_BYTES="$(/usr/bin/stat -f '%z' "$temporary")"
[ "$PREPARED_BYTES" -le 10485760 ] || fail "Prepared image larger than 10 MB."
/bin/chmod 600 "$temporary"
if [ "$mode" = "rotation" ] && [ -d "$lib_dir" ]; then
  "$NODE" "$SCRIPT_DIR/stage-theme.mjs" "$lib_dir" "$rotation_stage" >/dev/null
  "$NODE" -e '
    const theme = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8"));
    if (theme.id !== "wallpaper-rotation" || theme.image !== "background.jpg" || theme.brandSubtitle !== "WALLPAPER ROTATION") {
      throw new Error("The rotation theme directory belongs to another theme.");
    }
  ' "$rotation_stage/theme.json"
fi
/bin/mv -f "$temporary" "$prepared"
if [ "$mode" = "custom" ] || [ ! -d "$lib_dir" ]; then
  theme_args=(
    "$mode"
    --output-dir "$output_dir"
    --image "$image_name"
    --name "$THEME_NAME"
    --tagline "Make something wonderful."
    --quote "MAKE SOMETHING WONDERFUL"
    --appearance "$APPEARANCE"
    --safe-area "$SAFE_AREA"
    --task-mode "$TASK_MODE"
  )
  [ -n "$FOCUS_X" ] && theme_args+=(--focus-x "$FOCUS_X")
  [ -n "$FOCUS_Y" ] && theme_args+=(--focus-y "$FOCUS_Y")
  "$NODE" "$SCRIPT_DIR/write-theme.mjs" "${theme_args[@]}" >/dev/null
fi

if [ "$mode" = "rotation" ]; then
  "$NODE" "$INJECTOR" --check-payload --theme-dir "$rotation_stage" >/dev/null
  if [ -d "$lib_dir" ]; then
    /bin/mv -f "$prepared" "$lib_dir/$image_name"
  else
    /bin/mv "$rotation_stage" "$lib_dir"
  fi
  if [ "$APPLY_NOW" = "true" ]; then
    "$SCRIPT_DIR/switch-theme-macos.sh" --id "$theme_id" --lock-token "$THEME_SWITCH_LOCK_TOKEN" --no-apply --quiet
  fi
else
  /usr/bin/find "$output_dir" -maxdepth 1 -type f -name 'background.*' ! -name "$image_name" -delete
  if [ "$APPLY_NOW" = "true" ]; then
    /bin/mkdir -p "$lib_dir"
    /bin/cp -f "$THEME_DIR/$image_name" "$THEME_DIR/theme.json" "$lib_dir/"
  fi
  /bin/chmod 600 "$lib_dir/"* 2>/dev/null || true
fi

if [ -z "$FROM_LIBRARY" ]; then
  dest_lib_img="$IMAGES_DIR/$(/usr/bin/basename "$IMAGE")"
  src_dir="$(cd "$(dirname "$IMAGE")" && pwd -P)"
  img_dir="$(cd "$IMAGES_DIR" && pwd -P)"
  if [ "$src_dir/$(/usr/bin/basename "$IMAGE")" != "$img_dir/$(/usr/bin/basename "$IMAGE")" ]; then
    /bin/cp -f "$IMAGE" "$dest_lib_img" 2>/dev/null || true
  fi
fi

if [ "$APPLY_NOW" != "true" ]; then
  progress "$(dreamskin_text theme_ready_not_applied): ${THEME_NAME}"
  exit 0
fi

PORT=9341
if [ -f "$STATE_PATH" ]; then
  saved="$(state_field port 2>/dev/null || true)"
  [ -n "${saved:-}" ] && PORT="$saved"
fi

if [ "$ALLOW_START" != "true" ]; then
  session=""
  [ -f "$STATE_PATH" ] && session="$(state_field session 2>/dev/null || true)"
  if [ "$session" != "active" ]; then
    progress "$(dreamskin_text theme_ready_not_applied): ${THEME_NAME}"
    exit 0
  fi
fi

progress "$(dreamskin_text hot_reload)"
manage_operation_state="true"
[ "$OPERATION_STATE_OWNER" = "caller" ] && manage_operation_state="false"
if hot_reapply_theme "$PORT" 8000 "$OPERATION_TOKEN" "$OPERATION_PRESENTATION" \
  "$manage_operation_state"; then
  progress "$(dreamskin_text skin_applied): ${THEME_NAME}"
  exit 0
fi

if [ "$ALLOW_START" != "true" ]; then
  [ "$OPERATION_STATE_OWNER" != "caller" ] || exit 2
  progress "$(dreamskin_text theme_ready_not_applied): ${THEME_NAME}"
  exit 0
fi

progress "$(dreamskin_text starting_chatgpt_for_apply)"
if "$SCRIPT_DIR/start-dream-skin-macos.sh" --port "$PORT" --restart-existing; then
  progress "$(dreamskin_text skin_applied): ${THEME_NAME}"
  exit 0
fi

alert_user "$(dreamskin_text image_saved_apply_failed)"
exit 1
