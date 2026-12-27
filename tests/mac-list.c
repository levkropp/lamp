/* Test-only: the app's list of audio and video entries, without AppKit. Volume
   zero. HOME must be a scratch folder: positions are saved there. */
#include <CoreVideo/CoreVideo.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
extern int lamp_init(void),lamp_audio_init(void),lamp_list_open(const char**,unsigned),lamp_list_tick(void),lamp_list_move(int),lamp_list_restart(void),lamp_list_current(void);
extern int lamp_movie_tick(void),lamp_tick(void),lamp_resume_save(char**,unsigned,int,uint64_t);
extern char**lamp_copy_absolute_paths(char**,unsigned);
extern const char*lamp_list_path(void);extern void lamp_list_close(void),lamp_list_stop(void),lamp_set_volume(float),lamp_movie_seek(int64_t),lamp_seek(uint64_t);
extern unsigned lamp_movie_state,lamp_state,lamp_list_count,lamp_list_index,lamp_rate;extern int64_t lamp_movie_time,lamp_movie_end;extern uint64_t lamp_frames,lamp_allocated_bytes;
static uint64_t now(void){return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);}
static int part;
#define CHECK(x) do{if(!(x)){fprintf(stderr,"list line %d part %d: %s (current %d, movie %u at %lld of %lld, audio %u)\n",__LINE__,part,#x,lamp_list_current(),lamp_movie_state,(long long)lamp_movie_time,(long long)lamp_movie_end,lamp_state);exit(1);}}while(0)
static int turns;
static void turn(void){if(lamp_movie_state)lamp_movie_tick();else lamp_tick();turns+=lamp_list_tick();usleep(2000);}
static void spend(int ms){uint64_t e=now()+ms*1000000ull;while(now()<e)turn();}
#define UNTIL(x) do{uint64_t e=now()+20000000000ull;while(!(x)){CHECK(now()<e);turn();}}while(0)
static int movie(int i){return lamp_list_current()==i&&lamp_movie_state==1;}
static int sound(int i){return lamp_list_current()==i&&!lamp_movie_state&&lamp_state==1;}
static long saved(void){char p[2000];snprintf(p,2000,"%s/Library/Application Support/LAMP/resume",getenv("HOME"));struct stat s;return stat(p,&s)?-1:(long)s.st_size;}
int main(int argc,char**argv){
    /* short movie, tone, m4a, long movie, folder of playlists */
    CHECK(argc==6&&lamp_init()&&!lamp_audio_init()&&strstr(getenv("HOME"),"lamp-list-home"));lamp_set_volume(0);const char*a=argv[1],*t=argv[2],*m=argv[3],*l=argv[4];
    const char*mixed[]={a,t,"/nonexistent/missing.mp3",m,a};
    part=1;CHECK(lamp_list_open(mixed,5)==1&&lamp_list_count==5&&movie(0)&&!strcmp(lamp_list_path(),a));
    spend(150);lamp_movie_seek(lamp_movie_end-150000000);UNTIL(sound(1));CHECK(turns==1&&!strcmp(lamp_list_path(),t));
    part=2;/* gapless within the block, past the missing file, then the next movie */
    spend(150);lamp_seek(lamp_frames-lamp_rate/5);UNTIL(sound(3));CHECK(turns==1);spend(150);lamp_seek(lamp_frames-lamp_rate/5);UNTIL(movie(4));CHECK(turns==2);
    part=3;CHECK(lamp_list_move(1)==0&&movie(4));lamp_movie_seek(3500000000);CHECK(lamp_list_move(-1)==1&&lamp_movie_time==0&&movie(4));
    CHECK(lamp_list_move(-1)==2&&sound(3));spend(100);
    part=4;/* the engine skips a missing file forwards even when asked for the one before */
    CHECK(lamp_list_move(1)==2&&movie(4));spend(50);CHECK(lamp_list_move(-1)==2&&sound(3));spend(50);CHECK(lamp_list_move(-1)==1);spend(50);CHECK(sound(3));
    {const char*whole[]={a,t,m,a};CHECK(lamp_list_open(whole,4)==1&&lamp_list_move(1)==2&&sound(1)&&lamp_list_move(1)==1);UNTIL(sound(2));spend(50);CHECK(lamp_list_move(-1)==1);UNTIL(sound(1));spend(50);CHECK(lamp_list_move(-1)==2&&movie(0));CHECK(lamp_list_move(-1)==1&&movie(0));}
    CHECK(lamp_list_open(mixed,5)==1&&movie(0));
    part=5;CHECK(lamp_list_move(1)==2&&sound(1));spend(100);CHECK(lamp_list_move(1)==1);UNTIL(sound(3));CHECK(lamp_list_move(1)==2&&movie(4));
    part=6;/* the end, then all of it again */
    lamp_movie_seek(lamp_movie_end-100000000);turns=0;UNTIL(lamp_movie_state==3);spend(300);CHECK(lamp_movie_state==3&&turns==0&&lamp_list_current()==4);CHECK(lamp_list_restart()==1&&movie(0));
    lamp_list_stop();CHECK(!lamp_movie_state&&!lamp_state&&lamp_list_count==5);CHECK(lamp_list_restart()==1&&movie(0));lamp_list_close();CHECK(!lamp_list_count&&!lamp_list_path()&&!lamp_allocated_bytes);
    part=7;/* a position in a movie comes back; near its end the next entry does */
    const char*keep[]={t,l,a};CHECK(lamp_list_open(keep,3)==1&&sound(0)&&lamp_list_move(1)==2&&movie(1));lamp_movie_seek(9000000000);spend(200);int64_t left=lamp_movie_time;lamp_list_close();CHECK(saved()>0);
    CHECK(lamp_list_open(keep,3)==1&&movie(1)&&lamp_movie_time<=left&&left-lamp_movie_time<2000000);UNTIL(lamp_movie_time>left);
    lamp_movie_seek(lamp_movie_end-2000000000);lamp_list_close();CHECK(lamp_list_open(keep,3)==1&&movie(2)&&lamp_movie_time<1000000000);
    lamp_movie_seek(lamp_movie_end-1000000000);lamp_list_close();CHECK(lamp_list_open(keep,3)==1&&sound(0));lamp_list_close();
    part=8;/* one movie; barely started is not kept; replacing the list keeps the old one */
    CHECK(lamp_list_open(&l,1)==1);lamp_movie_seek(12000000000);CHECK(lamp_list_open(&a,1)==1&&movie(0));CHECK(lamp_list_open(&l,1)==1&&lamp_movie_time>11900000000&&lamp_movie_time<=12000000000);
    lamp_movie_seek(2000000000);lamp_list_stop();CHECK(lamp_list_restart()==1&&lamp_movie_time<1000000000);lamp_list_close();CHECK(lamp_list_open(&l,1)==1&&lamp_movie_time<1000000000);lamp_list_close();
    part=9;/* sound alone neither saves nor uses the command line's positions */
    const char*sounds[]={t,m};long before=saved();CHECK(lamp_list_open(sounds,2)==1&&sound(0));spend(100);CHECK(lamp_list_move(1)==1);UNTIL(sound(1));lamp_list_close();CHECK(saved()==before);
    char**keys=lamp_copy_absolute_paths((char**)sounds,2);CHECK(keys&&lamp_resume_save(keys,2,1,6000)==1);CHECK(lamp_list_open(sounds,2)==1&&sound(0));lamp_list_close();
    part=10;char list[2000];snprintf(list,2000,"%s/mixed.m3u",argv[5]);const char*one=list;CHECK(lamp_list_open(&one,1)==1&&lamp_list_count==3&&movie(0));CHECK(lamp_list_move(1)==2&&sound(1)&&lamp_list_move(1)==2&&movie(2));
    /* paths borrowed from the list itself */
    {const char*own=lamp_list_path();CHECK(lamp_list_open(&own,1)==1&&lamp_list_count==1&&movie(0));}
    part=11;const char*none="/nonexistent/video.mp4";CHECK(lamp_list_open(&none,1)==0&&lamp_state==4&&!lamp_movie_state);CHECK(lamp_list_tick()==0&&lamp_list_move(1)==0&&lamp_list_move(-1)==0);
    const char*bad[]={none,"/nonexistent/a.mp3",a};CHECK(lamp_list_open(bad,3)==1&&movie(2));lamp_list_close();lamp_list_close();CHECK(!lamp_list_restart()&&!lamp_allocated_bytes);
    printf("{\"parts\":%d}\n",part);return 0;}
