/*
 * NivoVK: the part of Linux's inotify that Wine's server uses, for macOS
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 *
 * Wine tells Windows programs about changes in a folder (ReadDirectoryChangesW) through inotify, which macOS doesn't
 * have, so there they never hear of any. Epic's launcher waits for such a change when it installs a game, and gives up
 * with "You do not have permission to install" (DP-06).
 *
 * The descriptor is a kqueue that watches each folder and the files in it. A folder event only says that something
 * changed, so the folder is listed again and compared with the last listing. Wine's server has one thread: no locks.
 */

#include "sys/inotify.h"
#undef read

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/stat.h>
#include <unistd.h>

// Each watched file keeps a descriptor open. Past this many, only new, deleted and renamed files are reported.
enum { MAX_FILE_FDS = 2048 };

struct entry {
  char *name;
  ino_t ino;
  bool dir, seen;
  int fd;  // -1: not watched
};

struct watch {
  struct watch *next;
  int wd, fd;
  dev_t dev;
  ino_t ino;
  struct entry *entries;
  size_t count;
};

struct queued {
  struct queued *next;
  size_t size;
  struct inotify_event ev;
};

static struct watch *watches;
static struct queued *queue, **queue_end = &queue;
static int last_wd, file_fds;
static uint32_t last_cookie;

static void push(int wd, uint32_t mask, uint32_t cookie, const char *name) {
  size_t len = (strlen(name) + 8) & ~(size_t)7;  // with its NUL, padded
  struct queued *q = calloc(1, sizeof(*q) + len);
  if (!q) return;
  q->size = sizeof(q->ev) + len;
  q->ev.wd = wd;
  q->ev.mask = mask;
  q->ev.cookie = cookie;
  q->ev.len = (uint32_t)len;
  strcpy(q->ev.name, name);
  *queue_end = q;
  queue_end = &q->next;
}

static void unwatch_file(struct entry *e) {
  if (e->fd < 0) return;
  close(e->fd);  // also takes it out of the kqueue
  e->fd = -1;
  file_fds--;
}

static void watch_file(int kq, struct watch *w, struct entry *e) {
  if (e->dir || e->fd >= 0 || file_fds >= MAX_FILE_FDS) return;
  // O_NONBLOCK: never wait for the other end of a pipe
  int fd = openat(w->fd, e->name, O_EVTONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) return;
  struct kevent k;
  EV_SET(&k, fd, EVFILT_VNODE, EV_ADD | EV_CLEAR, NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB, 0, (void *)(intptr_t)w->wd);
  if (kevent(kq, &k, 1, NULL, 0, NULL) < 0) {
    close(fd);
    return;
  }
  e->fd = fd;
  file_fds++;
}

static struct entry *find_name(struct entry *list, size_t count, const char *name) {
  for (size_t i = 0; i < count; i++)
    if (!strcmp(list[i].name, name)) return &list[i];
  return NULL;
}

static void free_entries(struct entry *list, size_t count) {
  for (size_t i = 0; i < count; i++) {
    unwatch_file(&list[i]);
    free(list[i].name);
  }
  free(list);
}

// Lists the folder again. Reports what is different unless this is the first listing.
static void scan(int kq, struct watch *w, bool report) {
  int fd = openat(w->fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  DIR *d = fd < 0 ? NULL : fdopendir(fd);
  if (!d) {
    if (fd >= 0) close(fd);
    return;
  }
  struct entry *now = NULL;
  size_t count = 0, room = 0;
  for (struct dirent *de; (de = readdir(d));) {
    if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, "..")) continue;
    if (count == room) {
      size_t more = room ? room * 2 : 32;
      struct entry *p = realloc(now, more * sizeof(*p));
      if (!p) break;
      now = p;
      room = more;
    }
    struct entry e = {.name = strdup(de->d_name), .ino = de->d_ino, .dir = de->d_type == DT_DIR, .fd = -1};
    if (!e.name) break;
    now[count++] = e;
  }
  closedir(d);

  // Same name and same file: keep its descriptor.
  for (size_t i = 0; i < count; i++) {
    struct entry *was = find_name(w->entries, w->count, now[i].name);
    if (!was) continue;
    was->seen = now[i].seen = true;
    if (was->ino == now[i].ino) {
      now[i].fd = was->fd;
      was->fd = -1;
    } else if (report) {
      push(w->wd, IN_MODIFY | (now[i].dir ? IN_ISDIR : 0), 0, now[i].name);  // replaced by another file
    }
  }
  for (size_t i = 0; report && i < w->count; i++) {
    struct entry *was = &w->entries[i];
    if (was->seen) continue;
    uint32_t dir = was->dir ? IN_ISDIR : 0;
    struct entry *to = NULL;
    for (size_t j = 0; j < count && !to; j++)
      if (!now[j].seen && now[j].ino == was->ino) to = &now[j];
    if (to) {
      to->seen = true;
      to->fd = was->fd;
      was->fd = -1;
      push(w->wd, IN_MOVED_FROM | dir, ++last_cookie, was->name);
      push(w->wd, IN_MOVED_TO | dir, last_cookie, to->name);
    } else {
      push(w->wd, IN_DELETE | dir, 0, was->name);
    }
  }
  for (size_t i = 0; i < count; i++) {
    watch_file(kq, w, &now[i]);
    if (report && !now[i].seen) {
      push(w->wd, IN_CREATE | (now[i].dir ? IN_ISDIR : 0), 0, now[i].name);
      // What was written before the file was watched
      struct stat st;
      if (!now[i].dir && !fstatat(w->fd, now[i].name, &st, AT_SYMLINK_NOFOLLOW) && st.st_size)
        push(w->wd, IN_MODIFY, 0, now[i].name);
    }
    now[i].seen = false;
  }
  free_entries(w->entries, w->count);
  w->entries = now;
  w->count = count;
}

static void free_watch(struct watch *w) {
  free_entries(w->entries, w->count);
  close(w->fd);
  free(w);
}

int inotify_init(void) {
  // Wine closes the last descriptor without removing its watches.
  while (watches) {
    struct watch *w = watches;
    watches = w->next;
    free_watch(w);
  }
  while (queue) {
    struct queued *q = queue;
    queue = q->next;
    free(q);
  }
  queue_end = &queue;
  int kq = kqueue();
  if (kq >= 0) fcntl(kq, F_SETFD, FD_CLOEXEC);
  return kq;
}

// The mask is ignored: Wine filters the events itself.
int inotify_add_watch(int kq, const char *path, uint32_t mask) {
  (void)mask;
  int fd = open(path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC);
  struct stat st;
  if (fd < 0) return -1;
  if (fstat(fd, &st) < 0) {
    close(fd);
    return -1;
  }
  for (struct watch *w = watches; w; w = w->next)
    if (w->dev == st.st_dev && w->ino == st.st_ino) {
      close(fd);
      return w->wd;
    }
  struct watch *w = calloc(1, sizeof(*w));
  struct kevent k;
  EV_SET(&k, fd, EVFILT_VNODE, EV_ADD | EV_CLEAR, NOTE_WRITE, 0, (void *)(intptr_t)(last_wd + 1));
  if (!w || kevent(kq, &k, 1, NULL, 0, NULL) < 0) {
    free(w);
    close(fd);
    return -1;
  }
  w->wd = ++last_wd;
  w->fd = fd;
  w->dev = st.st_dev;
  w->ino = st.st_ino;
  w->next = watches;
  watches = w;
  scan(kq, w, false);
  return w->wd;
}

int inotify_rm_watch(int kq, int wd) {
  (void)kq;
  for (struct watch **p = &watches; *p; p = &(*p)->next)
    if ((*p)->wd == wd) {
      struct watch *w = *p;
      *p = w->next;
      free_watch(w);
      return 0;
    }
  errno = EINVAL;
  return -1;
}

static void handle(int kq, const struct kevent *k) {
  if (k->filter != EVFILT_VNODE) return;
  struct watch *w = watches;
  while (w && w->wd != (int)(intptr_t)k->udata) w = w->next;
  if (!w) return;
  if ((int)k->ident == w->fd) {
    scan(kq, w, true);
    return;
  }
  for (size_t i = 0; i < w->count; i++) {
    if (w->entries[i].fd != (int)k->ident) continue;
    if (k->fflags & (NOTE_WRITE | NOTE_EXTEND)) push(w->wd, IN_MODIFY, 0, w->entries[i].name);
    else if (k->fflags & NOTE_ATTRIB) push(w->wd, IN_ATTRIB, 0, w->entries[i].name);
    return;
  }
}

ssize_t nivo_inotify_read(int kq, void *buf, size_t size) {
  struct kevent k[32];
  struct timespec none = {0};
  int n = kevent(kq, NULL, 0, k, 32, &none);
  for (int i = 0; i < n; i++) handle(kq, &k[i]);
  size_t used = 0;
  while (queue && used + queue->size <= size) {
    struct queued *q = queue;
    memcpy((char *)buf + used, &q->ev, q->size);
    used += q->size;
    queue = q->next;
    if (!queue) queue_end = &queue;
    free(q);
  }
  if (queue) {  // make the kqueue readable again for the rest
    struct kevent more;
    EV_SET(&more, 1, EVFILT_USER, EV_ADD | EV_CLEAR, NOTE_TRIGGER, 0, NULL);
    kevent(kq, &more, 1, NULL, 0, NULL);
  }
  if (!used) {  // Wine doesn't expect an empty read: give it an event without a name, which it skips
    struct inotify_event nothing = {.wd = -1};
    memcpy(buf, &nothing, sizeof(nothing));
    used = sizeof(nothing);
  }
  return (ssize_t)used;
}
