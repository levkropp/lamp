/* Test-only: play one file through at volume zero with the window's own
   wait-until-due pacing, and report lateness, drops and processor time. */
#include <CoreVideo/CoreVideo.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
extern int lamp_init(void),lamp_audio_init(void),lamp_movie_open(const char*),lamp_movie_tick(void);
extern int64_t lamp_movie_wait(void),lamp_movie_time,lamp_movie_end;extern void lamp_movie_toggle(void),lamp_movie_close(void),lamp_set_volume(float),lamp_movie_seek(int64_t);
extern unsigned lamp_movie_state;extern uint64_t lamp_movie_presented,lamp_movie_dropped,lamp_allocated_bytes;
static uint64_t now(void){return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);}
static double cpu(void){struct rusage r;getrusage(RUSAGE_SELF,&r);return r.ru_utime.tv_sec+r.ru_stime.tv_sec+(r.ru_utime.tv_usec+r.ru_stime.tv_usec)/1e6;}
int main(int argc,char**argv){
    if(argc!=2||!lamp_init()||lamp_audio_init())return 2;lamp_set_volume(0);
    uint64_t t=now();int r=lamp_movie_open(argv[1]);double open=(now()-t)/1e6;if(r){printf("{\"open\":%d}\n",r);return 1;}
    lamp_movie_toggle();uint64_t begin=now(),longest=0,wakeups=0;double c=cpu();
    while(lamp_movie_state==1){uint64_t a=now();lamp_movie_tick();a=now()-a;if(a>longest)longest=a;wakeups++;if(lamp_movie_state!=1)break;usleep((useconds_t)(lamp_movie_wait()/1000));}
    double wall=(now()-begin)/1e9,used=cpu()-c;uint64_t shown=lamp_movie_presented,dropped=lamp_movie_dropped,slow=0;unsigned state=lamp_movie_state;
    for(int i=1;i<8;i++){t=now();lamp_movie_seek(lamp_movie_end*i/8);t=now()-t;if(t>slow)slow=t;}
    lamp_movie_close();
    printf("{\"state\":%u,\"presented\":%llu,\"dropped\":%llu,\"seconds\":%.2f,\"cpu_percent\":%.1f,\"wakeups_per_second\":%.0f,\"longest_tick_ms\":%.1f,\"open_ms\":%.0f,\"slowest_seek_ms\":%.0f,\"leaked\":%llu}\n",state,(unsigned long long)shown,(unsigned long long)dropped,wall,100*used/wall,wakeups/wall,longest/1e6,open,slow/1e6,(unsigned long long)lamp_allocated_bytes);return 0;}
