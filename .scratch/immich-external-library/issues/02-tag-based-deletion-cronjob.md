# Tag-based deletion CronJob for the external library

Type: task
Status: open

The external library mount (`/mnt/photos-8tb`) is read-write, but Immich itself
never deletes originals. Deletion should be explicit and auditable: users tag
assets (e.g. `delete-me`) in Immich, and a separate CronJob removes the files
from the SMB share.

Sketch:

1. CronJob in `immich` calls the Immich API (in-cluster `immich-server:2283`)
   using an API key held in an imperative secret.
2. List assets carrying the trigger tag whose `originalPath` is inside
   `/mnt/photos-8tb`.
3. Move the files to `.trash/<date>/` on the share (hidden from Immich's
   default dot-file exclusion), then drop the tag.
4. Trigger a library scan; Immich marks the removed files offline so stale
   records can be cleared in the UI.
5. A second schedule (or the same job) purges `.trash/` entries older than the
   retention window.

Open questions: tag name and retention window; the job container must run as
root (the share is mounted with `uid=0`/`file_mode=0644`, so only root can
write) or the PV mount options must change.

## Comments
