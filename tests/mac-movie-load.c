/* Test-only: play one file through at volume zero with the window's own
   wait-until-due pacing, and report lateness, drops and processor time. */
#include <CoreVideo/CoreVideo.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
extern int lamp_init(void),lamp_audio_init(void),lamp_movie_open(const char*),lamp_movie_tick(void);
extern int64_t lamp_movie_wait(void),lamp_movie_time,lamp_movie_end;extern void lamp_movie_toggle(void),lamp_movie_close(void),lamp_set_volume(float),lamp_movie_seek(int64_t),lamp_movie_seek_soon(int64_t);extern CVPixelBufferRef lamp_movie_picture;
extern unsigned lamp_movie_state,lamp_movie_seeking;extern uint64_t lamp_movie_presented,lamp_movie_dropped,lamp_allocated_bytes;
static uint64_t now(void){return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);}
/* Progress on stderr, so that a timeout says where the time went. */
static uint64_t marked;static void phase(const char*s){uint64_t t=now();fprintf(stderr,"%s %.0f ms; ",s,(t-marked)/1e6);marked=t;}
static double cpu(void){struct rusage r;getrusage(RUSAGE_SELF,&r);return r.ru_utime.tv_sec+r.ru_stime.tv_sec+(r.ru_utime.tv_usec+r.ru_stime.tv_usec)/1e6;}
static uint64_t hash(void){CVPixelBufferRef b=lamp_movie_picture;uint64_t h=1469598103934665603ull;CVPixelBufferLockBaseAddress(b,1);for(int k=0;k<2;k++){const unsigned char*p=CVPixelBufferGetBaseAddressOfPlane(b,k);size_t n=CVPixelBufferGetBytesPerRowOfPlane(b,k),y=CVPixelBufferGetHeightOfPlane(b,k),w=CVPixelBufferGetWidthOfPlane(b,k);for(size_t i=0;i<y;i+=7)for(size_t j=0;j<w;j+=3)h=(h^p[i*n+j])*1099511628211ull;}CVPixelBufferUnlockBaseAddress(b,1);return h;}
int main(int argc,char**argv){
    if(argc!=2||!lamp_init()||lamp_audio_init())return 2;lamp_set_volume(0);
    uint64_t t=now();int r=lamp_movie_open(argv[1]);double open=(now()-t)/1e6;if(r){printf("{\"open\":%d}\n",r);return 1;}
    marked=now();lamp_movie_toggle();phase("start");uint64_t begin=now(),longest=0,wakeups=0;double c=cpu();
    while(lamp_movie_state==1){uint64_t a=now();lamp_movie_tick();a=now()-a;if(a>longest)longest=a;wakeups++;if(lamp_movie_state!=1)break;usleep((useconds_t)(lamp_movie_wait()/1000));}
    double wall=(now()-begin)/1e9,used=cpu()-c;uint64_t shown=lamp_movie_presented,dropped=lamp_movie_dropped,slow=0;unsigned state=lamp_movie_state;
    phase("play");uint64_t pictures[8],stall=0,sliced=0;int wrong=0;
    for(int i=1;i<8;i++){t=now();lamp_movie_seek(lamp_movie_end*i/8);t=now()-t;if(t>slow)slow=t;pictures[i]=hash();}
    phase("seeks");
    /* The same seeks between window events: how long is the window held? */
    for(int i=7;i>0;i--){uint64_t start=t=now();lamp_movie_seek_soon(lamp_movie_end*i/8);t=now()-t;if(t>stall)stall=t;
        while(lamp_movie_seeking){t=now();lamp_movie_tick();t=now()-t;if(t>stall)stall=t;usleep(1000);}t=now()-start;if(t>sliced)sliced=t;wrong+=hash()!=pictures[i];}
    phase("background seeks");
    /* Closing in the middle of a long seek, at different depths. */
    uint64_t closing=0;for(int i=0;i<6;i++){lamp_movie_seek_soon(lamp_movie_end-1);for(int k=0;k<i*6;k++){lamp_movie_tick();usleep(1000);}t=now();lamp_movie_close();t=now()-t;if(t>closing)closing=t;if(lamp_allocated_bytes||lamp_movie_picture||lamp_movie_open(argv[1]))return 3;phase("close and open");}
    lamp_movie_close();
    printf("{\"state\":%u,\"presented\":%llu,\"dropped\":%llu,\"seconds\":%.2f,\"cpu_percent\":%.1f,\"wakeups_per_second\":%.0f,\"longest_tick_ms\":%.1f,\"open_ms\":%.0f,\"slowest_seek_ms\":%.0f,\"slowest_sliced_seek_ms\":%.0f,\"longest_stall_ms\":%.1f,\"slowest_close_ms\":%.1f,\"wrong_pictures\":%d,\"leaked\":%llu}\n",state,(unsigned long long)shown,(unsigned long long)dropped,wall,100*used/wall,wakeups/wall,longest/1e6,open,slow/1e6,sliced/1e6,stall/1e6,closing/1e6,wrong,(unsigned long long)lamp_allocated_bytes);return 0;}
