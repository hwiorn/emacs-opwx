CFLAGS ?= -Wall
LDFLAGS ?= -static
all: opener

opener: opener.o
	$(CC) $(LDFLAGS) -o $@ $^
clean:
	$(RM) *.o opener
