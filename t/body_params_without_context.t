use strict;
use warnings;
use Test::More;
use HTTP::Request::Common;
use Plack::Test;

# body_parameters is a lazy attribute whose builder is
# Catalyst::Request::prepare_body_parameters. Moose calls a builder with no
# arguments, so whenever the parameters are built that way the context is
# undef. A multipart/form-data body with an ordinary (non-file) field
# populates HTTP::Body's part_data, and that path used to call
# $c->config on the undef context and die. The normal request cycle passes
# $c explicitly, so the builder is only reached when body parsing is
# deferred (parse_on_demand), when something reads $c->req->body before
# Catalyst parses it, or via Catalyst::Engine::prepare_body_parameters,
# which used to drop the $c it was given.

{
  package TestOnDemand::Controller::Root;
  use base 'Catalyst::Controller';
  __PACKAGE__->config(namespace => '');

  sub params :Local {
    my ($self, $c) = @_;
    $c->res->body('name=' . ($c->req->params->{name} // 'UNDEF'));
  }

  # Through the engine method: the value is decoded only if $c reached
  # Catalyst::Request::prepare_body_parameters.
  sub engine :Local {
    my ($self, $c) = @_;
    $c->engine->prepare_body_parameters($c);
    $c->res->body('len=' . length($c->req->body_params->{name} // ''));
  }

  $INC{'TestOnDemand/Controller/Root.pm'} = __FILE__;

  package TestOnDemand;
  use Catalyst;
  __PACKAGE__->config(parse_on_demand => 1);
  __PACKAGE__->setup;
}

{
  package TestEarlyBody::Controller::Root;
  use base 'Catalyst::Controller';
  __PACKAGE__->config(namespace => '');

  sub params :Local {
    my ($self, $c) = @_;
    $c->res->body('name=' . ($c->req->params->{name} // 'UNDEF'));
  }

  $INC{'TestEarlyBody/Controller/Root.pm'} = __FILE__;

  package TestEarlyBody;
  use Moose;
  use Catalyst;
  # Reading the raw body first sets _body, so Catalyst::prepare_body returns
  # early and the parameters are later built lazily.
  after prepare_path => sub { my $raw = shift->req->body };
  __PACKAGE__->setup;
}

{
  package TestDefault::Controller::Root;
  use base 'Catalyst::Controller';
  __PACKAGE__->config(namespace => '');

  sub params :Local {
    my ($self, $c) = @_;
    $c->res->body('name=' . ($c->req->params->{name} // 'UNDEF'));
  }

  $INC{'TestDefault/Controller/Root.pm'} = __FILE__;

  package TestDefault;
  use Catalyst;
  __PACKAGE__->setup;
}

my $multipart = sub {
  POST $_[0], Content_Type => 'form-data', Content => [ name => $_[1] // 'alice' ];
};

for my $app (qw(TestOnDemand TestEarlyBody)) {
  test_psgi $app->psgi_app, sub {
    my $cb = shift;
    my $res = $cb->($multipart->('/params'));
    is $res->code, 200, "$app: multipart text field built lazily does not die";
    is $res->content, 'name=alice', "$app: multipart field value";

    $res = $cb->(POST '/params', [ name => 'alice' ]);
    is $res->code, 200, "$app: urlencoded body";
    is $res->content, 'name=alice', "$app: urlencoded field value";
  };
}

test_psgi(TestOnDemand->psgi_app, sub {
  my $res = shift->($multipart->('/engine', "caf\xc3\xa9"));
  is $res->code, 200, 'Engine::prepare_body_parameters with a multipart body';
  is $res->content, 'len=4', 'Engine::prepare_body_parameters passes $c (field decoded)';
});

test_psgi(TestDefault->psgi_app, sub {
  my $res = shift->($multipart->('/params'));
  is $res->code, 200, 'default config: multipart';
  is $res->content, 'name=alice', 'default config: multipart field value';
});

done_testing;
