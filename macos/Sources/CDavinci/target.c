/* The CDavinci target has no C implementation: it exposes the headers of the
   prebuilt libdavinci_client.a. SwiftPM still links one object per target, so
   this empty translation unit gives the linker that object. */
typedef int davinci_client_target_has_no_sources;
