#define GDK_PIXBUF_ENABLE_BACKEND 1
#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gdk-pixbuf/gdk-pixbuf-io.h>
#include <librsvg/rsvg.h>
#include <cairo.h>
#include <string.h>
typedef struct { GdkPixbufModuleSizeFunc size_func; GdkPixbufModulePreparedFunc prepared_func; gpointer user_data; GByteArray *data; GdkPixbuf *pixbuf; } Ctx;
static gpointer begin_load(GdkPixbufModuleSizeFunc sf, GdkPixbufModulePreparedFunc pf, GdkPixbufModuleUpdatedFunc uf, gpointer ud, GError **err){(void)uf; Ctx*c=g_new0(Ctx,1); c->size_func=sf; c->prepared_func=pf; c->user_data=ud; c->data=g_byte_array_new(); return c;}
static gboolean inc_load(gpointer ctxv, const guchar*b, guint n, GError**e){(void)e; Ctx*c=ctxv; g_byte_array_append(c->data,b,n); return TRUE;}
static gboolean render_ctx(Ctx*c, GError**error){
  GError*err=NULL; RsvgHandle*h=rsvg_handle_new_from_data(c->data->data, c->data->len, &err);
  if(!h){ if(error) *error=err; else g_clear_error(&err); return FALSE; }
  double dw=0,dh=0; rsvg_handle_get_intrinsic_size_in_pixels(h,&dw,&dh);
  int width=dw>0?(int)(dw+0.5):64,height=dh>0?(int)(dh+0.5):64; if(width<=0)width=64; if(height<=0)height=64;
  if(c->size_func){ int sw=width, sh=height; c->size_func(&sw,&sh,c->user_data); /* ignore requested scale, use intrinsic */ }
  RsvgRectangle vr={0,0,width,height};
  cairo_surface_t* surf=cairo_image_surface_create(CAIRO_FORMAT_ARGB32,width,height);
  cairo_t* cr=cairo_create(surf);
  rsvg_handle_render_document(h,cr,&vr,&err); cairo_destroy(cr);
  if(err){ if(error)*error=err; cairo_surface_destroy(surf); g_object_unref(h); return FALSE; }
  /* convert ARGB32 (premultiplied BGRA on LE) to GdkPixbuf RGBA */
  unsigned char* px=cairo_image_surface_get_data(surf); int stride=cairo_image_surface_get_stride(surf);
  GdkPixbuf* pb=gdk_pixbuf_new(GDK_COLORSPACE_RGB,FALSE,8,width,height);
  guchar* out=gdk_pixbuf_get_pixels(pb); int rs=gdk_pixbuf_get_rowstride(pb);
  for(int y=0;y<height;y++){ const unsigned char* s=px+y*stride; guchar* d=out+y*rs;
    for(int x=0;x<width;x++){ unsigned char B=s[x*4+0],G=s[x*4+1],R=s[x*4+2],A=s[x*4+3]; if(A==0){d[x*3+0]=0;d[x*3+1]=0;d[x*3+2]=0;} else if(A==255){d[x*3+0]=R;d[x*3+1]=G;d[x*3+2]=B;} else {d[x*3+0]=(R*255)/A; d[x*3+1]=(G*255)/A; d[x*3+2]=(B*255)/A;} } }
  cairo_surface_destroy(surf); g_object_unref(h);
  c->pixbuf=pb;
  if(c->prepared_func) c->prepared_func(pb,NULL,c->user_data);
  return TRUE;
}
static gboolean stop_load(gpointer ctxv, GError**error){ Ctx*c=ctxv; gboolean ok=render_ctx(c,error); if(c->data) g_byte_array_free(c->data,TRUE); if(c->pixbuf) g_object_unref(c->pixbuf); g_free(c); return ok; }
static GdkPixbuf* load_file(FILE*f, GError**error){ Ctx*c=begin_load(NULL,NULL,NULL,NULL,error); guchar buf[8192]; size_t n; while((n=fread(buf,1,sizeof buf,f))>0) inc_load(c,buf,n,error); GdkPixbuf*r=NULL; if(render_ctx(c,error)) r=g_object_ref(c->pixbuf); g_byte_array_free(c->data,TRUE); if(c->pixbuf) g_object_unref(c->pixbuf); g_free(c); return r; }
G_MODULE_EXPORT void fill_vtable(GdkPixbufModule*module){ module->begin_load=begin_load; module->stop_load=stop_load; module->load_increment=inc_load; module->load=load_file; }
static const char *svg_mimes[] = {"image/svg+xml","image/svg","image/svg-xml","image/vnd.adobe.svg+xml",NULL};
static const char *svg_exts[] = {"svg","svgz",NULL};
static GdkPixbufModulePattern svg_sig[] = {{"<svg",NULL,100},{"<?xml",NULL,0},{NULL,NULL,0}};
static GdkPixbufModulePattern svg_sig2[] = {{"<"," x!x",0},{NULL,NULL,0}};
G_MODULE_EXPORT void fill_info(GdkPixbufFormat *info){
  memset(info,0,sizeof(*info)); info->name=(gchar*)"svg"; info->signature=svg_sig; info->domain=(gchar*)"librsvg"; info->description=(gchar*)"Scalable Vector Graphics"; info->mime_types=(gchar**)svg_mimes; info->extensions=(gchar**)svg_exts; info->flags=GDK_PIXBUF_FORMAT_SCALABLE|GDK_PIXBUF_FORMAT_THREADSAFE; info->license=(gchar*)"LGPL";
}
