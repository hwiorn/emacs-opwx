CFLAGS ?= -Wall
LDFLAGS ?= -static
all: opener
RM ?= rm
CP ?= cp

opener: opener.o
	$(CC) $(LDFLAGS) -o $@ $^
clean:
	$(RM) *.o opener
