#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <stdlib.h>

//chdir
//sudo
//
int main(int argc, char ** argv)
{
  //TODO: parse argc
  char ** pass_argv;
  int i, n = 1;
  if(argc <= 1)
    return 0;

  if(daemon(0, 0) < 0)
    perror("daemonize error");

  pass_argv = (char**) malloc(argc - n + 1);
  pass_argv[0] = "sh";
  pass_argv[1] = "-c";
  for(i = 0; i < argc - n; i++)
    pass_argv[2 + i] = argv[i + n];
  pass_argv[2 + argc - n] = 0;

  if(execvp("sh", pass_argv) < 0)
    perror("execvp error");

  return 0;
}
