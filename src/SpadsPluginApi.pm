# SpadsPluginApi: SPADS plugin API
#
# Copyright (C) 2013-2026  Yann Riou <yaribzh@gmail.com>
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.
#

package SpadsPluginApi;

use strict;

use File::Spec::Functions qw'catdir';
use List::Util qw'any none';

use Exporter 'import';
our @EXPORT=qw/$spadsVersion $spadsDir loadPythonPlugin get_flag fix_string import_constants getBosses getLobbyState getSpringPid getSpringServerType getTimestamps getUserPref getRunningBattle getConfMacros getCurrentVote getPlugin getPluginList addSpadsCommandHandler removeSpadsCommandHandler addLobbyCommandHandler removeLobbyCommandHandler addSpringCommandHandler removeSpringCommandHandler registerLuaMsg unregisterLuaMsg addLuaMsgHandler removeLuaMsgHandler forkProcess forkCall removeProcessCallback createDetachedProcess addTimer removeTimer addSocket removeSocket getLobbyInterface getSpringInterface getSpadsConf getSpadsConfFull getPluginConf isSettingValueAllowed slog updateSetting secToTime secToDayAge formatList formatArray formatFloat formatInteger getDirModifTime applyBattlePreset applyHostingPreset applyPreset quit cancelQuit closeBattle rehost cancelCloseBattle getUserAccessLevel broadcastMsg sayBattleAndGame sayPrivate sayBattle sayBattleUser sayChan sayGame answer invalidSyntax queueLobbyCommand loadArchives LOBBY_STATE_DISCONNECTED LOBBY_STATE_CONNECTING LOBBY_STATE_CONNECTED LOBBY_STATE_LOGGED_IN LOBBY_STATE_SYNCHRONIZED LOBBY_STATE_OPENING_BATTLE LOBBY_STATE_BATTLE_OPENED/;

my $apiVersion='0.49';

our $spadsVersion=$::SPADS_VERSION;
our $spadsDir=$::CWD;

*LOBBY_STATE_DISCONNECTED=\&::LOBBY_STATE_DISCONNECTED;
*LOBBY_STATE_CONNECTING=\&::LOBBY_STATE_CONNECTING;
*LOBBY_STATE_CONNECTED=\&::LOBBY_STATE_CONNECTED;
*LOBBY_STATE_LOGGED_IN=\&::LOBBY_STATE_LOGGED_IN;
*LOBBY_STATE_SYNCHRONIZED=\&::LOBBY_STATE_SYNCHRONIZED;
*LOBBY_STATE_OPENING_BATTLE=\&::LOBBY_STATE_OPENING_BATTLE;
*LOBBY_STATE_BATTLE_OPENED=\&::LOBBY_STATE_BATTLE_OPENED;

sub getVersion {
  return $apiVersion;
}

sub hasEvalError {
  if($@) {
    chomp($@);
    return 1;
  }else{
    return 0;
  }
}

*getCallerPlugin=\&SimpleEvent::getOriginPackage;

################################
# Python plugins specific
################################

my $pythonReloadPrefix;
my %pythonApiFlags;
sub initPythonInterpreter {
  my $spadsConf=shift;
  my $inlinePythonTmpDir=catdir($spadsConf->{conf}{instanceDir},'.InlinePython.tmp');
  if(! -d $inlinePythonTmpDir && ! mkdir($inlinePythonTmpDir)) {
    $spadsConf->{log}->log("Unable to create temporary directory \"$inlinePythonTmpDir\" for Inline::Python used by plugin ".getCallerPlugin().": $!",1);
    return 0;
  }
  my ($escapedPluginsDir,$escapedInlinePythonTmpDir)=map {quotemeta($_)} ($spadsConf->{conf}{pluginsDir},$inlinePythonTmpDir);
  my $pythonBootstrap=<<"PYTHON_BOOTSTRAP_END";
import sys,signal,perl
sys.path.append(r'$escapedPluginsDir')
signal.signal(signal.SIGINT,signal.SIG_DFL)
PYTHON_BOOTSTRAP_END
  eval "use Inline Python => \"$pythonBootstrap\", directory => \"$escapedInlinePythonTmpDir\""; ## no critic (ProhibitStringyEval)
  if(hasEvalError()) {
    $spadsConf->{log}->log('Unable to initialize Python environement for plugin '.getCallerPlugin().": $@",1);
    return 0;
  }
  if($^O eq 'MSWin32') {
    $pythonApiFlags{can_fork}=$Inline::Python::Boolean::false;
    $pythonApiFlags{can_add_socket}=$Inline::Python::Boolean::false;
  }else{
    $pythonApiFlags{can_fork}=$Inline::Python::Boolean::true;
    $pythonApiFlags{can_add_socket}=$Inline::Python::Boolean::true;
  }
  if(Inline::Python::py_eval('hasattr(perl.eval("$0"),"decode")',0)) {
    $pythonApiFlags{use_byte_string}=$Inline::Python::Boolean::true;
    $spadsConf->{log}->log('The version of Inline::Python currently in use converts Perl strings to Python byte strings',2);
  }else{
    $pythonApiFlags{use_byte_string}=$Inline::Python::Boolean::false;
  }
  my $r_pythonVersion=Inline::Python::py_eval('[sys.version_info[i] for i in range(0,3)]',0);
  if(! defined $r_pythonVersion->[0] || ! defined $r_pythonVersion->[1]) {
    $spadsConf->{log}->log('Unable to initialize Python environement for plugin '.getCallerPlugin().': failed to determine Python version',1);
    return 0;
  }
  if($r_pythonVersion->[0] > 2) {
    $pythonReloadPrefix=$r_pythonVersion->[1]>3?'importlib':'imp';
    Inline::Python::py_eval("import $pythonReloadPrefix");
    $pythonReloadPrefix.='.';
  }else{
    $pythonReloadPrefix='';
  }
  my $pythonGetAttrSub=sub { my ($s,$a)=@_; return $s->{$a}; };
  ${SpadsConf::}{__getattr__}=$pythonGetAttrSub;
  ${SpringAutoHostInterface::}{__getattr__}=$pythonGetAttrSub;
  ${SpringLobbyInterface::}{__getattr__}=$pythonGetAttrSub;
  $spadsConf->{log}->log('Initialized Python interpreter v'.join('.',@{$r_pythonVersion}[0,1,2]),3);
  return 1;
}

sub loadPythonPlugin {
  my $spadsConf=shift;
  return 0 unless(defined($pythonReloadPrefix) || initPythonInterpreter($spadsConf));
  my $pluginName=getCallerPlugin();
  my $pythonModule=lc($pluginName);
  my $pythonLoadModule=<<"PYTHON_LOADMODULE_END";
if '$pythonModule' in dir():
    for attr in dir($pythonModule):
        if attr not in ('__name__', '__file__'):
            delattr($pythonModule, attr)
    $pythonModule = ${pythonReloadPrefix}reload($pythonModule)
else:
    import $pythonModule
PYTHON_LOADMODULE_END
  my $escapedInlinePythonTmpDir=quotemeta(catdir($spadsConf->{conf}{instanceDir},'.InlinePython.tmp'));
  eval "use Inline Python => \"$pythonLoadModule\", directory => \"$escapedInlinePythonTmpDir\", force_build => 1"; ## no critic (ProhibitStringyEval)
  if(hasEvalError()) {
    $spadsConf->{log}->log("Unable to load Python module for plugin $pluginName: $@",1);
    return 0;
  }
  my %pythonModuleNamespace = Inline::Python::py_study_package($pythonModule);
  if(! exists $pythonModuleNamespace{classes}{$pluginName}) {
    $spadsConf->{log}->log("Unable to load Python module for plugin $pluginName: Python class \"$pluginName\" not found",1);
    return 0;
  }
  foreach my $function (@{$pythonModuleNamespace{functions}}) {
    next unless(any {$function eq $_} (qw'getVersion getRequiredSpadsVersion getParams getDependencies'));
    Inline::Python::py_bind_func("${pluginName}::$function",$pythonModule,$function);
  }
  Inline::Python::py_bind_class($pluginName,$pythonModule,$pluginName,@{$pythonModuleNamespace{classes}{$pluginName}});
  return 1;
}

sub get_flag {
  my $flag=shift;
  ::slog("SpadsPluginApi::get_flag() called with unknown flag: $flag",2) unless(exists $pythonApiFlags{$flag});
  return $pythonApiFlags{$flag};
}

sub fix_string { map {utf8::upgrade($_)} @_; return @_ }

my %MAIN_CONSTANTS=(
  exitCodes => [qw'
                EXIT_SUCCESS
                EXIT_FAILURE
                EXIT_USAGE
                EXIT_CONFIG
                EXIT_DEPENDENCY
                EXIT_CONFLICT
                EXIT_INPUTDATA
                EXIT_SYSTEM
                EXIT_SOFTWARE
                EXIT_REMOTE
                EXIT_CERTIFICATE
                EXIT_LOGIN
                '],
  lobbyState => [qw'
                 LOBBY_STATE_DISCONNECTED
                 LOBBY_STATE_CONNECTING
                 LOBBY_STATE_CONNECTED
                 LOBBY_STATE_LOGGED_IN
                 LOBBY_STATE_SYNCHRONIZED
                 LOBBY_STATE_OPENING_BATTLE
                 LOBBY_STATE_BATTLE_OPENED'],
  loadArchivesMode => [qw'
                       LOADARCHIVES_DEFAULT
                       LOADARCHIVES_RELOAD
                       LOADARCHIVES_GAME_ONLY
                       '],
    );
push(@{$MAIN_CONSTANTS{all}},@{$MAIN_CONSTANTS{$_}}) foreach(keys %MAIN_CONSTANTS);
sub import_constants {
  my ($fromModule,@constants)=@_;
  $fromModule//='main';
  @constants=(':all') unless(@constants);

  if(! defined($pythonReloadPrefix)) {
    ::slog('SpadsPluginApi::import_constants() called while no Python plugin is loaded',1);
    return 0;
  }

  my $pluginName=getCallerPlugin();
  my $pythonModule=lc($pluginName);

  if(! Inline::Python::py_eval("'$pythonModule' in dir()",0)) {
    ::slog("SpadsPluginApi::import_constants() called by plugin \"$pluginName\" which is not a Python plugin or not a plugin fully initialized by SPADS yet",1);
    return 0;
  }

  if($fromModule !~ /^[a-zA-Z_][\w\:]*$/) {
    ::slog("SpadsPluginApi::import_constants() called by plugin \"$pluginName\" on invalid module name \"$fromModule\"",1);
    return 0;
  }

  if(! exists $::{"${fromModule}::"}) {
    ::slog("Unable to import constant from module \"$fromModule\" by plugin \"$pluginName\", module is not loaded",2);
    return 0;
  }

  my @constantNames;
  foreach my $constantToken (@constants) {
    $constantToken=':all' if($constantToken eq '*');
    if($constantToken =~ /^:(.+)$/) {
      my $exportTag=$1;
      my $r_constantNames;
      if($fromModule eq 'main') {
        $r_constantNames=$MAIN_CONSTANTS{$exportTag};
      }else{
        if(! (exists $::{"${fromModule}::"}{EXPORT_TAGS} && defined *{$::{"${fromModule}::"}{EXPORT_TAGS}}{HASH})) {
          ::slog("SpadsPluginApi::import_constants() called by plugin \"$pluginName\" with tag parameter on module $fromModule which has no export tag",1);
          return 0;
        }
        $r_constantNames=*{$::{"${fromModule}::"}{EXPORT_TAGS}}{HASH}{$exportTag};
      }
      if(ref $r_constantNames ne 'ARRAY') {
        ::slog("SpadsPluginApi::import_constants() called by plugin \"$pluginName\" with unknown export tag \"$exportTag\" for "
               .($fromModule eq 'main' ? 'main namespace' : "$fromModule module"),2);
        return 0;
      }
      push(@constantNames,@{$r_constantNames});
    }else{
      if($constantToken !~ /^[\w\-]+$/) {
        ::slog("SpadsPluginApi::import_constants() called by plugin \"$pluginName\" with invalid constant name \"$constantToken\"",2);
        return 0;
      }
      push(@constantNames,$constantToken);
    }
  }

  my @pythonCmds;
  foreach my $constantName (@constantNames) {
    next unless($constantName =~ /^[\w\-]+$/);
    my $constantValue = eval "${fromModule}::$constantName()"; ## no critic (ProhibitStringyEval)
    if(! defined $constantValue) {
      ::slog("SpadsPluginApi::import_constants() called by plugin \"$pluginName\" with invalid constant \"$constantName\" for $fromModule module",2);
      next;
    }
    if(ref $constantValue) {
      ::slog("SpadsPluginApi::import_constants() called by plugin \"$pluginName\" with non-scalar constant \"$constantName\" from $fromModule module",2);
      next;
    }
    $constantValue="\"$constantValue\"" unless($constantValue =~ /^-?\d+(\.\d+)?$/);
    push(@pythonCmds,"$pythonModule.__dict__[\"$constantName\"] = $constantValue");
  }

  my $nbImportedConstants = scalar @pythonCmds;
  Inline::Python::py_eval(join("\n",@pythonCmds))
      if($nbImportedConstants);

  return $nbImportedConstants;
}

################################
# Accessors
################################

sub getBosses {
  return \%::bosses;
}

sub getConfMacros {
  return \%::confMacros;
}

sub getCurrentVote {
  return \%::currentVote;
}

sub getLobbyInterface {
  return $::lobby;
}

sub getLobbyState {
  return $::lobbyState;
}

sub getRunningBattle {
  return $::p_runningBattle;
}

sub getSpadsConf {
  return \%::conf;
}

sub getSpadsConfFull {
  return $::spads;
}

sub getSpringInterface {
  return $::autohost;
}

sub getSpringPid {
  return $::springPid;
}

sub getSpringServerType {
  return $::springServerType;
}

sub getTimestamps {
  return \%::timestamps;
}

sub getUserPref { ::getUserPref(@_) }

################################
# Plugin management
################################

sub getPlugin {
  my $pluginName=shift;
  $pluginName=getCallerPlugin() unless(defined $pluginName);
  return $::plugins{$pluginName};
}

sub getPluginConf {
  my $plugin=shift;
  $plugin=getCallerPlugin() unless(defined $plugin);
  return $::spads->{pluginsConf}{$plugin}{conf} if(exists $::spads->{pluginsConf}{$plugin});
}

sub getPluginList {
  return \@::pluginsOrder;
}

################################
# Handlers management
################################

sub addLobbyCommandHandler {
  my ($p_handlers,$priority,$isPreCallback)=@_;
  my $plugin=getCallerPlugin();
  foreach my $r_handler (values %{$p_handlers}) {
    $r_handler=SimpleEvent::encapsulateCallback($r_handler,$plugin) unless(ref $r_handler eq 'CODE');
  }
  $priority//=$plugin;
  if($isPreCallback) {
    $::lobby->addPreCallbacks($p_handlers,$priority);
  }else{
    $::lobby->addCallbacks($p_handlers,0,$priority);
  }
}

sub addSpadsCommandHandler {
  my ($p_handlers,$replace)=@_;
  my $plugin=getCallerPlugin();
  foreach my $r_handler (values %{$p_handlers}) {
    $r_handler=SimpleEvent::encapsulateCallback($r_handler,$plugin) unless(ref $r_handler eq 'CODE');
  }
  $replace=0 unless(defined $replace);
  foreach my $commandName (keys %{$p_handlers}) {
    my $lcName=lc($commandName);
    if(exists $::spadsCmdHandlers{$lcName} && (! $replace)) {
      ::slog("Ignoring addSpadsCommandHandler for plugin $plugin (\"$lcName\" command already exists)",2);
    }else{
      $::spadsCmdHandlers{$lcName}=$p_handlers->{$commandName};
    }
  }
}

sub addSpringCommandHandler {
  my ($p_handlers,$priority)=@_;
  my $plugin=getCallerPlugin();
  foreach my $r_handler (values %{$p_handlers}) {
    $r_handler=SimpleEvent::encapsulateCallback($r_handler,$plugin) unless(ref $r_handler eq 'CODE');
  }
  $priority//=$plugin;
  $::autohost->addCallbacks($p_handlers,0,$priority);
}

sub removeLobbyCommandHandler {
  my ($p_commands,$priority,$isPreCallback)=@_;
  $priority//=getCallerPlugin();
  if($isPreCallback) {
    $::lobby->removePreCallbacks($p_commands,$priority);
  }else{
    $::lobby->removeCallbacks($p_commands,$priority);
  }
}

sub removeSpadsCommandHandler {
  my $p_commands=shift;
  my $plugin=getCallerPlugin();
  foreach my $commandName (@{$p_commands}) {
    my $lcName=lc($commandName);
    delete $::spadsCmdHandlers{$lcName};
  }
}

sub removeSpringCommandHandler {
  my ($p_commands,$priority)=@_;
  $priority//=getCallerPlugin();
  $::autohost->removeCallbacks($p_commands,$priority);
}

################################
# Lua messages management
################################

sub registerLuaMsg {
  if(defined $_[5] && ref $_[5] ne 'CODE') {
    $::autohost->registerLuaMsg(@_[0..4],SimpleEvent::encapsulateCallback($_[5],getCallerPlugin()),$_[6]);
  }else{
    $::autohost->registerLuaMsg(@_);
  }
}

sub unregisterLuaMsg { $::autohost->unregisterLuaMsg(@_) }

sub addLuaMsgHandler {
  my ($msgName,$r_handler,$priority)=@_;
  my $plugin=getCallerPlugin();
  $r_handler=SimpleEvent::encapsulateCallback($r_handler,$plugin) unless(ref $r_handler eq 'CODE');
  $priority//=$plugin;
  $::autohost->addLuaMsgHandler($msgName,$r_handler,$priority);
}

sub removeLuaMsgHandler {
  my ($msgName,$priority)=@_;
  $priority//=getCallerPlugin();
  $::autohost->removeLuaMsgHandler($msgName,$priority);
}

################################
# Forking processes
################################

sub forkProcess {
  my ($p_processFunction,$p_endCallback,$preventQueuing)=@_;
  $preventQueuing//=1;
  my ($childPid,$procHdl) = SimpleEvent::forkProcess($p_processFunction, sub { &{$p_endCallback}($_[1],$_[2],$_[3],$_[0]) },$preventQueuing);
  ::slog('Failed to fork process for plugin '.getCallerPlugin().' !',1) if($childPid == 0);
  return wantarray() ? ($childPid,$procHdl) : $childPid;
}

sub forkCall {
  my ($childPid,$procHdl) = SimpleEvent::forkCall(@_);
  ::slog('Failed to fork process for function call by plugin '.getCallerPlugin().' !',1) if($childPid == 0);
  return wantarray() ? ($childPid,$procHdl) : $childPid;
}

sub removeProcessCallback {
  my $res=SimpleEvent::removeProcessCallback(@_);
  ::slog('Failed to remove process callback for plugin '.getCallerPlugin().' !',1) unless($res);
  return $res;
}

sub createDetachedProcess {
  my $res = SimpleEvent::createDetachedProcess(@_);
  ::slog('Failed to create detached process for plugin '.getCallerPlugin().' !',1) unless($res);
  return $res;
}

################################
# Timers management
################################

sub addTimer {
  my ($name,$delay,$interval,$p_callback)=@_;
  $name=getCallerPlugin().'::'.$name;
  return SimpleEvent::addTimer($name,$delay,$interval,$p_callback);
}

sub removeTimer {
  my $name=shift;
  $name=getCallerPlugin().'::'.$name;
  return SimpleEvent::removeTimer($name);
}

################################
# Sockets management
################################

sub addSocket {
  if(my $rc=SimpleEvent::registerSocket(@_)) {
    return $rc;
  }else{
    ::slog('Unable to add socket for plugin '.getCallerPlugin().' !',2);
    return 0;
  }
}

sub removeSocket {
  if(SimpleEvent::unregisterSocket(@_)) {
    return 1;
  }else{
    ::slog('Unable to remove socket for plugin '.getCallerPlugin().' !',2);
    return 0;
  }
}

################################
# SPADS operations
################################

sub applyBattlePreset {
  ::applyBPreset(@_);
}

sub applyHostingPreset {
  ::applyHPreset(@_);
}

sub applyPreset {
  ::applyPreset(@_);
}

sub cancelCloseBattle {
  ::cancelCloseBAttleAfterGame();
}

sub cancelQuit {
  my $reason=shift;
  ::cancelQuitAfterGame($reason);
}

sub closeBattle {
  ::closeBattleAfterGame(@_);
}

sub getUserAccessLevel {
  ::getUserAccessLevel(@_);
}

sub loadArchives {
  my ($r_callback,$printModUpdateMsg,$mode)=@_;
  $r_callback=SimpleEvent::encapsulateCallback($r_callback,getCallerPlugin())
      if(defined $r_callback && ref $r_callback ne 'CODE');
  ::loadArchives($r_callback,$printModUpdateMsg,$mode);
}

sub queueLobbyCommand {
  ::queueLobbyCommand(@_);
}

sub quit {
  my ($type,$reason,$exitCode)=@_;
  $exitCode//=0;
  {1 => \&::quitAfterGame,
   2 => \&::restartAfterGame,
   3 => \&::quitWhenOnlySpec,
   4 => \&::restartWhenOnlySpec,
   5 => \&::quitWhenEmpty,
   6 => \&::restartWhenEmpty}->{$type}->($reason,$exitCode);
}

sub rehost {
  ::rehostAfterGame(@_);
}

sub slog {
  my ($m,$l)=@_;
  my $plugin=getCallerPlugin();
  $m="<$plugin> $m";
  ::slog($m,$l);
}

sub isSettingValueAllowed {
  my ($type,$settingName,$value)=@_;
  my $plugin=getCallerPlugin();
  if($type eq 'set') {
    if(! exists $::spads->{values}{$settingName}) {
      ::slog("Invalid isSettingValueAllowed call from plugin $plugin: unknown setting \"$settingName\"",2);
      return 0;
    }
    return ::checkGlobalSettingValue($settingName,$value);
  }elsif($type eq 'bSet') {
    my $allowed=::checkBattleSettingValue(lc($settingName),$value);
    if($allowed < 0) {
      ::slog("Invalid isSettingValueAllowed call from plugin $plugin: \"$settingName\" is not a valid battle setting for current mod and map",2);
      return 0;
    }
    return $allowed;
  }elsif($type eq 'hSet') {
    if(! exists $::spads->{hValues}{$settingName}) {
      ::slog("Invalid isSettingValueAllowed call from plugin $plugin: unknown hosting setting \"$settingName\"",2);
      return 0;
    }
    return ::checkHostingSettingValue($settingName,$value);
  }
  ::slog("Invalid isSettingValueAllowed call from plugin $plugin: unknown setting type \"$type\"",2);
  return 0;
}

sub updateSetting {
  my ($type,$name,$value)=@_;
  my $plugin=getCallerPlugin();
  if($type eq 'set') {
    if(! exists $::spads->{conf}{$name}) {
      ::slog("Ignoring updateSetting call from plugin $plugin: unknown setting \"$name\"",2);
      return 0;
    }
    $::spads->{conf}{$name}=$value;
    %::conf=%{$::spads->{conf}};
    ::applySettingChange($name);
  }elsif($type eq 'bSet') {
    my $lcName=lc($name);
    $::spads->{bSettings}{$lcName}=$value;
    if($::lobbyState >= 6) {
      ::sendBattleSetting($lcName);
      ::applyMapBoxes() if($lcName eq 'startpostype');
    }
  }elsif($type eq 'hSet') {
    if(! exists $::spads->{hSettings}{$name}) {
      ::slog("Ignoring updateSetting call from plugin $plugin: unknown hosting setting \"$name\"",2);
      return 0;
    }
    $::spads->{hSettings}{$name}=$value;
    ::updateTargetMod() if($name eq 'modName');
  }else{
    ::slog("Ignoring updateSetting call from plugin $plugin: unknown setting type \"$type\"",2);
    return 0;
  }
  $::timestamps{autoRestore}=time;
  return 1;
}

################################
# AutoHost messaging system
################################

sub answer {
  ::answer(@_);
}

sub broadcastMsg {
  ::broadcastMsg(@_);
}

sub invalidSyntax {
  ::invalidSyntax(@_);
}

sub sayBattle {
  ::sayBattle(@_);
}

sub sayBattleAndGame {
  ::sayBattleAndGame(@_);
}

sub sayBattleUser {
  ::sayBattleUser(@_);
}

sub sayChan {
  ::sayChan(@_);
}

sub sayGame {
  ::sayGame(@_);
}

sub sayPrivate {
  ::sayPrivate(@_);
}

################################
# Time utils
################################

sub getDirModifTime {
  ::getDirModifTime(@_);
}

sub secToDayAge {
  ::secToDayAge(@_);
}

sub secToTime {
  ::secToTime(@_);
}

################################
# Data formatting
################################

sub formatArray {
  ::formatArray(@_);
}

sub formatFloat {
  ::formatNumber(@_);
}

sub formatInteger {
  ::formatInteger(@_);
}

sub formatList {
  ::formatList(@_);
}

1;

__END__

=head1 NAME

SpadsPluginApi - SPADS Plugin API

=head1 SYNOPSIS

  package MyPlugin;

  use strict;

  use SimpleLog ':logLevel';
  use SpadsPluginApi;

  my $pluginVersion='0.1';
  my $requiredSpadsVersion='0.11';

  sub getVersion { return $pluginVersion }
  sub getRequiredSpadsVersion { return $requiredSpadsVersion }

  sub new {
    my $class=shift;
    my $self = {};
    bless($self,$class);
    slog("Plugin loaded (version $pluginVersion)",L_NOTICE);
    return $self;
  }

  1;

=for highlighter python

  import perl
  spads=perl.MyPlugin

  pluginVersion = '0.1'
  requiredSpadsVersion = '0.12.29'

  def getVersion(pluginObject):
      return pluginVersion

  def getRequiredSpadsVersion(pluginName):
      return requiredSpadsVersion


  class MyPlugin:

      def __init__(self,context):
          spads.import_constants('SimpleLog',':logLevel')
          spads.slog("Plugin loaded (version %s)" % pluginVersion,L_NOTICE)

=for highlighter

=head1 DESCRIPTION

C<SpadsPluginApi> is a Perl module implementing the plugin API for SPADS. This
API allows anyone to add new features as well as customize existing SPADS
features (such as balancing algorithms, battle status presentation, players
skills management, command aliases...).

This API relies on plugin callback functions (implemented by SPADS plugins),
which can in turn call plugin API functions (implemented by SPADS core) and
access shared SPADS data.

Plugins can be coded in Perl (since SPADS 0.11) or Python (since SPADS 0.12.29).

=head1 PYTHON SPECIFIC NOTES

=head2 How to read the documentation

This documentation was mostly written when SPADS was only supporting plugins
coded in Perl, so types for function parameters and return values are described
using Perl terminology, with Perl sigils (C<%> for hash, C<@> for array, C<$>
for scalars). For Python plugins, these sigils just need to be ignored and the
equivalent internal Python types must be used instead (Python dictionaries
instead of Perl hashes, Python lists instead of Perl arrays, Python tuples
instead of Perl lists, Python C<None> value instead of Perl C<undef> value...).

In order to call functions from the plugin API, Python plugins must first import
the special package named C<perl>. The plugin API is then available from the
module of this package that is named after the plugin. The convention is to
assign this module to the global variable C<spads> within the local namespace
(refer to L</SYNOPSIS> for an example of a Python plugin named C<MyPlugin>
calling the C<slog> function of the API). Therefore, it is assumed in the plugin
API documentation that Python plugins always start with these two lines
(replacing C<MyPlugin> by the actual plugin name):

=for highlighter python

  import perl
  spads=perl.MyPlugin

=for highlighter

=head2 Perl strings conversions

SPADS uses the C<Inline::Python> Perl module to interface Perl code with Python
code. Unfortunately, some versions of this module don't auto-convert Perl
strings entirely when used with Python 3 (Python 2 is unaffected): depending on
the version of Python and the version of the C<Inline::Python> Perl module used
by your system, it is possible that the Python plugin callbacks receive Python
byte strings as parameters instead of normal Python strings. In order to
mitigate this problem, the plugin API offers both a way to detect from the
Python plugin code if current system is affected (by calling the L</get_flag>
function with parameter C<'use_byte_string'>), and a way to workaround the
problem by calling a dedicated L</fix_string> function which fixes the string
values if needed. Python plugins can also choose to implement their own pure
Python function which fixes strings coming from SPADS if needed like this for
example:

=for highlighter python

  def fix_spads_string(spads_string):
      if hasattr(spads_string,'decode'):
          return spads_string.decode('utf-8')
      return spads_string
  
  def fix_spads_strings(*spads_strings):
      fixed_strings=[]
      for spads_string in spads_strings:
          fixed_strings.append(fix_spads_string(spads_string))
      return fixed_strings

=for highlighter

=head2 Windows limitations

On Windows systems, Perl emulates the C<fork> functionality using threads. As
the C<Inline::Python> Perl module used by SPADS to interface with Python code
isn't thread-safe, the fork functions of the plugin API (L</forkProcess> and
L</forkCall>) aren't available from Python plugins when running on a Windows
system. On Windows systems, using native Win32 processes for parallel processing
is recommended anyway. Plugins can check if the fork functions of the plugin API
are available by calling the L</get_flag> Python specific plugin API function
with parameter C<'can_fork'>, instead of checking by themselves if the current
system is Windows.

Automatic asynchronous socket management (L</addSocket> plugin API function) is
also unavailable for Python plugins on Windows systems (this is due to the file
descriptor numbers being thread-specific on Windows, preventing SPADS from
accessing sockets opened in Python interpreter scope). However, it is still
possible to manage asynchronous sockets manually, for example by hooking the
SPADS event loop (L</eventLoop> plugin callback) to perform non-blocking
C<select> with C<0> timeout (refer to L<Python select documentation|https://docs.python.org/3/library/select.html#select.select>).
Plugins can check if the L</addSocket> function of the plugin API is available by
calling the L</get_flag> Python specific plugin API function with parameter
C<'can_add_socket'>, instead of checking by themselves if the current system is
Windows.

=head1 LOGGING SYSTEM

SPADS logging system is based on the L<SimpleLog|https://github.com/Yaribz/SimpleLog>
Perl module. This system is made available for plugins through the C<slog>
function of the plugin API:

=over 2

=item C<slog($message,$level)>

This function uses SPADS logging system to write a message in main SPADS log
file.

C<$message> is the log message

C<$level> is the log level of the message: C<0> (critical), C<1> (error), C<2>
(warning), C<3> (notice), C<4> (info), C<5> (debug)

=back

Three sets of log level constants are available to avoid using the hard-coded
numbers listed above:

=over 2

=item * Full length constants (export tag C<:logLevel>): C<L_CRITICAL>,
C<L_ERROR>, C<L_WARNING>, C<L_NOTICE>, C<L_INFO>, C<L_DEBUG>

=item * Short length constants (export tag C<:logLvl>): C<L_CRIT>, C<L_ERR>,
C<L_WARN>, C<L_NOTC>, C<L_INFO>, C<L_DBG>

=item * Constants with 3-character level (export tag C<:logLvl3>): C<L_CRI>,
C<L_ERR>, C<L_WRN>, C<L_NTC>, C<L_INF>, C<L_DBG>

=back

Plugin developers should choose one (or several) of them and import the
corresponding export tag(s) from the C<SimpleLog> module, like this for example
(for Python plugins, refer to the L</import_constants> function for more details
about how imports work):

  # Import the log level constants at start of the plugin module
  use SimpleLog ':logLevel';

  [...]

    # Use the log level constants anywhere in the plugin code
    slog("Example of log message",L_NOTICE);

=for highlighter python

  class MyPlugin:

      def __init__(self,context):

          # Import the log level constants from the plugin constructor
          spads.import_constants('SimpleLog',':logLevel')

  [...]

      # Use the log level constants anywhere in the plugin code
      spads.slog("Example of log message",L_NOTICE)

=for highlighter

Note: For clarity in the plugin API documentation, log level constants are
always used when calling the C<slog> function. However, the import code shown
above is not repeated in each code example. It is always assumed that the log
level constants have already been imported by the plugin. The documentation uses
the full length form of the constants, but this is just a convention. You can
choose the constants that best suit your coding style.

=head1 CALLBACK FUNCTIONS

The callback functions are called from SPADS core and implemented by SPADS
plugins. SPADS plugins are actually Perl or Python classes instanciated as
objects. So most callback functions are called as object methods and receive a
reference to the plugin object as first parameter. The exceptions are the
constructor (Perl: C<new> receives the class/plugin name as first parameter,
Python: C<__init__> receives the plugin object being created as first
parameter), and a few other callbacks which are called/checked before the plugin
object is actually created: C<getVersion> and C<getRequiredSpadsVersion>
(mandatory callbacks), C<getParams> and C<getDependencies> (optional callbacks).

=head2 Mandatory callbacks

To be valid, a SPADS plugin must implement at least these 3 callbacks:

=over 2

=item [Perl] C<new($pluginName,$context)> . . . . [Python] C<__init__(self,context)>

This is the plugin constructor, it is called when SPADS (re)loads the plugin.

The C<$context> parameter is a string which indicates in which context the
plugin constructor has been called: C<"autoload"> means the plugin is being
loaded automatically at startup, C<"load"> means the plugin is being loaded
manually using C<< !plugin <pluginName> load >> command, C<"reload"> means the
plugin is being reloaded manually using C<< !plugin <pluginName> reload >>
command.

In case of error preventing the plugin from starting, this function must return
C<undef> (for Perl plugins) or raise an exception (for Python plugins). It is
important to maintain state consistency: if the plugin had already successfully
registered handlers on lobby commands, SPADS commands, Spring commands or Lua
messages for example, then all these actions should be canceled before returning
from the constructor. This ensures that a subsequent attempt to load the plugin
should be possible once the error has been resolved, without requiring a restart
of SPADS.

=item C<getVersion($self)>

returns the plugin version number (example: C<"0.1">).

=item C<getRequiredSpadsVersion($pluginName)>

returns the required minimum SPADS version number (example: C<"0.11">).

=back

=head2 Configuration callback

SPADS plugins can use the core SPADS configuration system to manage their own
configuration parameters. This way, all configuration management tools in place
(parameter values checking, C<!reloadconf> etc.) can be reused by the plugins. To
do so, the plugin must implement following configuration callback:

=over 2

=item C<getParams($pluginName)>

This callback must return a reference to an array containing 2 elements. The
first element is a reference to a hash containing the plugin global settings
declarations, the second one is the same but for plugin preset settings
declarations. These hashes use setting names as keys, and references to array of
allowed types as values. The types must be either strings that match the keys of
the C<%paramTypes> hash defined in C<SpadsConf.pm> file, or custom functions to
implement custom value checks. Such custom value checking functions take 2
parameters: the value to check as first parameter and a boolean specifying if
the value is the default value (i.e. first value declared in the definition, for
preset settings) as second parameter. The function must return C<true> if the
value is valid, or C<false> if it is invalid (refer to examples below).

As for global SPADS core settings, the global settings of the plugin cannot be
changed dynamically except by editing and reloading the configuration files (for
example by using the C<!reloadConf> command). The global settings are defined
before the preset definition sections in the plugin configuration file. Only one
definition is allowed for each global setting, and only one value can be
configured in each global setting definition. Global settings aren't impacted
by preset changes. Global settings should be used for the structural
parameterization of the plugin, which isn't supposed to be modified during
runtime and isn't useful from end user point of view (for example file/directory
path settings...).

As for SPADS core preset settings, the preset settings of the plugin can be
changed dynamically (using the C<< !plugin <pluginName> set <settingName> <settingValue> >>
command for example, or simply by changing current global preset). The preset
settings are defined in the preset definition sections of the plugin
configuration file, after the global plugin settings. The preset settings can be
defined multiple times (once in each preset declaration section). Multiple
values can be configured in each preset setting definition (values are separated
by pipe character C<|>, the first value is the default value applied when
loading the preset and the remaining values are the other allowed values).
Preset settings are impacted by preset changes. Preset settings should be used
for settings that need to be visible by end users and/or modifiable easily at
runtime.

Example of implementation:

  my %globalPluginParams = ( MyGlobalSetting1 => ['integer'],
                             MyGlobalSetting2 => ['ipAddr']);
  my %presetPluginParams = ( MyPresetSetting1 => ['readableFile','null'],
                             MyPresetSetting2 => ['bool', \&myCustomSettingValueCheck] );

  sub myCustomSettingValueCheck {
    my ($settingValue,$isDefault)=@_;
    return $settingValue eq 'true' || $settingValue eq 'false'
  }

  sub getParams { return [\%globalPluginParams,\%presetPluginParams] }

=for highlighter python

  def myCustomSettingValueCheck(settingValue,isDefault):
      return settingValue == 'true' or settingValue == 'false'

  globalPluginParams = { 'MyGlobalSetting1': ['integer'],
                         'MyGlobalSetting2': ['ipAddr'] }
  presetPluginParams = { 'MyPresetSetting1': ['readableFile','null'],
                         'MyPresetSetting2': ['bool', myCustomSettingValueCheck], };

  def getParams(pluginName):
      return [ globalPluginParams , presetPluginParams ]

=for highlighter

In these examples, the preset setting C<MyPresetSetting2> is declared as
supporting both the values of the predefined type "bool" and the values allowed
by the custom function C<myCustomSettingValueCheck>. The predefined type "bool"
allows values C<0> and C<1>. The custom function C<myCustomSettingValueCheck>
allows values C<"true"> and C<"false">. So in the end the allowed values for the
preset setting C<MyPresetSetting2> are: C<0>, C<1>, C<"true"> and
C<"false">.

=back

=head2 Dependencies callback

SPADS plugins can use data and functions from other plugins (dependencies). But
this can only work if the plugin dependencies are loaded before the plugin
itself. That's why following callback should be used by such dependent plugins
to declare their dependencies, which will allow SPADS to perform the check for
them.
Also, SPADS will automatically unload dependent plugins when one of their
dependencies is unloaded.

=over 2

=item C<getDependencies($pluginName)>

This callback must return the plugin dependencies (list of plugin names).

Example of implementation:

  sub getDependencies { return ('SpringForumInterface','MailAlerts') }

=for highlighter python

  def getDependencies(pluginName):
      return ('SpringForumInterface','MailAlerts')

=for highlighter

=back

=head2 Event-based callbacks

Following callbacks are triggered by events from various sources (SPADS, Spring
lobby, Spring server...):

=over 2

=item C<onBattleClosed($self)>

This callback is called when the battle lobby of the autohost is closed.

=item C<onBattleOpened($self)>

This callback is called when the battle lobby of the autohost is opened.

=item C<onBattlePresetApplied($self,$oldBattlePresetName,$newBattlePresetName)>

This callback is called each time a battle preset is applied (this doesn't
include battle presets applied as part of global presets).

C<$oldBattlePresetName> is the name of the previous battle preset

C<$newBattlePresetName> is the name of the new battle preset

=item C<onGameEnd($self,\%endGameData)>

This callback is called each time a game hosted by the autohost ends.

The C<\%endGameData> parameter is a reference to a hash containing all the data
stored by SPADS concerning the game that just ended. It is recommended to use a
data printing function (such as the C<Dumper> function from the standard
C<Data::Dumper> module included in Perl core) to check the content of this hash
for the desired data.

=item C<onHostingPresetApplied($self,$oldHostingPresetName,$newHostingPresetName)>

This callback is called each time a hosting preset is applied (this doesn't
include hosting presets applied as part of global presets).

C<$oldHostingPresetName> is the name of the previous hosting preset

C<$newHostingPresetName> is the name of the new hosting preset

=item C<onJoinBattleRequest($self,$userName,$ipAddr)>

This callback is called each time a client requests to join the battle lobby
managed by the autohost.

C<$userName> is the name of the user requesting to join the battle

C<$ipAddr> is the IP address of the user requesting to join the battle

This callback must return:

C<0> if the user is allowed to join the battle

C<1> if the user isn't allowed to join the battle (without explicit reason)

C<< "<explicit reason string>" >> if the user isn't allowed to join the battle,
with explicit reason

=item C<onJoinedBattle($self,$userName)>

This callback is called each time a user joins the battle lobby of the autohost.

C<$userName> is the name of the user who just joined the battle lobby

=item C<onLeftBattle($self,$userName)>

This callback is called each time a user leaves the battle lobby of the autohost.

C<$userName> is the name of the user who just left the battle lobby

=item C<onLobbyConnected($self,$lobbyInterface)>

Deprecated (refer to L</onLobbySynchronized>).

The C<onLobbyConnected> callback has been renamed to C<onLobbySynchronized>
since SPADS v0.13.35. It can still be used under the name C<onLobbyConnected>
for the sake of backward compatibility, however this name is misleading so its
usage under this name is not recommended (the callback is only called when the
lobby connection is fully synchronized, i.e. when all the initial commands sent
by the lobby server after successfully logging in have been received).

=item C<onLobbyDisconnected($self)>

This callback is called each time the autohost is disconnected from the lobby
server.

=item C<onLobbyLoggedIn($self,$lobbyInterface)>

This callback is called each time the autohost successfully logins on the lobby
server. It is one of the three callbacks triggered when a new connection
to the lobby server is established. These callbacks are called in following
order:

=over 4

=item * 1) L<onLobbyLogin|/onLobbyLogin> (called when trying to login)

=item * 2) C<onLobbyLoggedIn> (called when successfully logged in)

=item * 3) L<onLobbySynchronized|/onLobbySynchronized> (called when state is
synchronized with server)

=back

The C<$lobbyInterface> parameter is the instance of the
L<SpringLobbyInterface|https://github.com/Yaribz/SpringLobbyInterface> module
used by SPADS. It is the same object as the one returned by the
L</getLobbyInterface> accessor (refer to the documentation of this accessor for
details about the methods that can be called on this object).

Note: This callback is the ideal place for a plugin to register its lobby
command handlers using the L</addLobbyCommandHandler> function of the plugin
API, if this plugin needs to process the commands sent by the lobby server
during the initial lobby state synchronization phase (i.e. commands sent before
the C<LOGININFOEND> command). For plugins that do not require being called back
during the initial lobby state synchronization phase, the
L</onLobbySynchronized> callback should be used instead to register the lobby
command handlers.

=item C<onLobbyLogin($self,$lobbyInterface)>

This callback is called each time the autohost tries to login on the lobby
server. It is one of the three callbacks triggered when a new connection to the
lobby server is established. These callbacks are called in following order:

=over 4

=item * 1) C<onLobbyLogin> (called when trying to login)

=item * 2) L<onLobbyLoggedIn|/onLobbyLoggedIn> (called when successfully logged
in)

=item * 3) L<onLobbySynchronized|/onLobbySynchronized> (called when state is
synchronized with server)

=back

The C<$lobbyInterface> parameter is the instance of the
 L<SpringLobbyInterface|https://github.com/Yaribz/SpringLobbyInterface> module
used by SPADS. It is the same object as the one returned by the
L</getLobbyInterface> accessor (refer to the documentation of this accessor for
details about the methods that can be called on this object).

=item C<onLobbySynchronized($self,$lobbyInterface)>

This callback is called each time the autohost completes the lobby state
synchronization phase, which occurs after successfully logging in. It is one of
the three callbacks triggered when a new connection to the lobby server is
established. These callbacks are called in following order:

=over 4

=item * 1) L<onLobbyLogin|/onLobbyLogin> (called when trying to login)

=item * 2) L<onLobbyLoggedIn|/onLobbyLoggedIn> (called when successfully logged
in)

=item * 3) C<onLobbySynchronized> (called when state is synchronized with
server)

=back

The C<$lobbyInterface> parameter is the instance of the
 L<SpringLobbyInterface|https://github.com/Yaribz/SpringLobbyInterface> module
used by SPADS. It is the same object as the one returned by the
L</getLobbyInterface> accessor (refer to the documentation of this accessor for
details about the methods that can be called on this object).

Note: This callback is the ideal place for a plugin to register its lobby
command handlers using the L</addLobbyCommandHandler> function of the plugin
API, as long as this plugin does not need to process the commands sent by the
lobby server during the initial lobby state synchronization phase (i.e. commands
sent before the C<LOGININFOEND> command). For plugins that require being called
back during the initial lobby state synchronization phase, the
L</onLobbyLoggedIn> callback must be used instead to register the lobby command
handlers.

=item C<onPresetApplied($self,$oldPresetName,$newPresetName)>

This callback is called each time a global preset is applied.

C<$oldPresetName> is the name of the previous global preset

C<$newPresetName> is the name of the new global preset

=item C<onPrivateMsg($self,$userName,$message)>

This callback is called each time the autohost receives a private message.

C<$userName> is the name of the user who sent a private message to the autohost

C<$message> is the private message received by the autohost

This callback must return:

C<0> if the message can be processed by other plugins and SPADS core

C<1> if the message must not be processed by other plugins and SPADS core (this
prevents logging)

=item C<onReloadConf($self,$keepSettings)>

This callback is called each time the SPADS configuration is reloaded.

C<$keepSettings> is a boolean parameter indicating if current settings must be
kept.

This callback must return:

C<0> if an error occurred while reloading the plugin configuration

C<1> if the plugin configuration has been reloaded correctly

=item C<onSettingChange($self,$settingName,$oldValue,$newValue)>

This callback is called each time a setting of the plugin configuration is
changed (using C<< !plugin <pluginName> set ... >> command).

C<$settingName> is the name of the updated setting

C<$oldValue> is the previous value of the setting

C<$newValue> is the new value of the setting

=item C<onSpringStart($self,$springPid)>

This callback is called each time a Spring process is launched to host a game.

C<$springPid> is the PID of the Spring process that has just been launched.

=item C<onSpringStop($self,$springPid)>

This callback is called each time the Spring process ends.

C<$springPid> is the PID of the Spring process that just ended.

=item C<onUnload($self,$context)>

This callback is called when the plugin is unloaded. If the plugin has added
handlers for SPADS command, lobby commands, or Spring commands, then they must
be removed here. If the plugin has added timers or forked process callbacks,
they should also be removed here. If the plugin handles persistent data, then
these data must be serialized and written to persistent storage here.

The C<$context> parameter is a string which indicates in which context the
callback has been called: C<"exiting"> means the plugin is being unloaded
because SPADS is exiting, C<"restarting"> means the plugin is being unloaded
because SPADS is restarting, C<"unload"> means the plugin is being unloaded
manually using C<< !plugin <pluginName> unload >> command, C<"reload"> means the
plugin is being reloaded manually using C<< !plugin <pluginName> reload >>
command.

=item C<onVoteRequest($self,$source,$user,\@command,\%remainingVoters)>

This callback is called each time a vote is requested by a player.

C<$source> indicates the way the vote has been requested (C<"pv">: private lobby
message, C<"battle">: battle lobby message, C<"chan">: master lobby channel
message, C<"game">: in game message)

C<$user> is the name of the user requesting the vote

C<\@command> is an array reference containing the command for which a vote is
requested

C<\%remainingVoters> is a reference to a hash containing the players allowed to
vote. This hash is indexed by player names. Perl plugins can filter these
players by removing the corresponding entries from the hash directly, but Python
plugins must use the alternate method based on the return value described below.

This callback must return C<0> to prevent the vote call from happening, or C<1>
to allow it without changing the remaining voters list, or an array reference
containing the player names that should be removed from the remaining voters
list.

=item C<onVoteStart($self,$user,\@command)>

This callback is called each time a new vote poll is started.

C<$user> is the name of the user who started the vote poll

C<\@command> is an array reference containing the command for which a vote is
started

=item C<onVoteStop($self,$voteResult)>

This callback is called each time a vote poll is stoped.

C<$voteResult> indicates the result of the vote: C<-1> (vote failed), C<0> (vote
cancelled), C<1> (vote passed)

=item C<postSpadsCommand($self,$command,$source,$user,\@params,$commandResult)>

This callback is called each time a SPADS command has been called.

C<$command> is the name of the command (without the parameters)

C<$source> indicates the way the command has been called (C<"pv">: private lobby
message, C<"battle">: battle lobby message, C<"chan">: master lobby channel
message, C<"game">: in game message)

C<$user> is the name of the user who called the command

C<\@params> is a reference to an array containing the parameters of the command

C<$commandResult> indicates the result of the command (if it is defined and set
to C<0> then the command failed, in all other cases the command succeeded)

=item C<preGameCheck($self,$force,$checkOnly,$automatic)>

This callback is called each time a game is going to be launched, to allow
plugins to perform pre-game checks and prevent the game from starting if needed.

C<$force> is C<1> if the game is being launched using C<!forceStart> command,
C<0> else

C<$checkOnly> is C<1> if the callback is being called in the context of a vote
call, C<0> else

C<$automatic> is C<1> if the game is being launched automatically through
autoStart functionality, C<0> else

The return value must be the reason for preventing the game from starting (for
example C<"too many players for current map">), or C<1> if no reason can be given,
or C<undef> to allow the game to start.

=item C<preSpadsCommand($self,$command,$source,$user,\@params)>

This callback is called each time a SPADS command is called, just before it is
actually executed. This callback is called after the C<commandRightsOverride>
callback.

C<$command> is the name of the command (without the parameters)

C<$source> indicates the way the command has been called (C<"pv">: private lobby
message, C<"battle">: battle lobby message, C<"chan">: master lobby channel
message, C<"game">: in game message)

C<$user> is the name of the user who called the command

C<\@params> is a reference to an array containing the parameters of the command

This callback must return C<0> to prevent the command from being processed by
other plugins and SPADS core, or C<1> to allow it.

=back

=head2 Customization callbacks

Following callbacks are called by SPADS during specific operations to allow
plugins to customize features (more callbacks can be added on request):

=over 2

=item C<addStartScriptTags($self,\%additionalData)>

This callback is called when a Spring start script is generated, just before
launching the game. It allows plugins to declare additional scrip tags which
will be written in the start script.

C<\%additionalData> is a reference to a hash which must be updated by Perl
plugins by adding the desired keys/values. For example a Perl plugin can add a
modoption named C<hiddenoption> with value C<test> like this:
C<$additionalData{"game/modoptions/hiddenoption"}="test">. For tags to be added
in player sections, the special key C<playerData> must be used. This special key
must point to a hash associating each account ID to a hash containing the tags
to add in the corresponding player section (subsections can be created by using
nested hashes). For tags to be added in AI bot sections, the special key
C<aiData> must be used. This special key must point to a hash associating each
AI bot name to a hash containing the tags to add in the corresponding AI bot
section (subsections can be created by using nested hashes).

Note for Python plugins: As Python plugins cannot modify the data structures
passed as parameters to the callbacks, an alternate way to implement this
callback is offered. Instead of modifying the C<additionnalData> dictionary
directly, the callback can return a new dictionary containing the entries which
must be added. For example a Python plugin can add a tag named C<CommanderLevel>
set to value C<8> in the player section of the player whose account ID is
C<1234> like this: C<return {'playerData': { '1234': { 'CommanderLevel': 8 } } }>

=item C<balanceBattle($self,\%players,\%bots,$clanMode,$nbTeams,$teamSize)>

This callback is called each time SPADS needs to balance a battle and evaluate
the resulting balance quality. It allows plugins to replace the built-in balance
algorithm.

C<\%players> is a reference to a hash containing the players in the battle
lobby. This hash is indexed by player names, and the values are references to a
hash containing player data. For balancing, you should only need to access the
players skill as follows: C<< $players->{<playerName>}{skill} >>

C<\%bots> is a reference to a hash containing the bots in the battle lobby. This
hash has the exact same structure as C<\%players>.

C<$clanMode> is the current clan mode which must be applied to the balance
(refer to L<clanMode|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#set:clanMode>
preset setting documentation). C<< <maxUnbalance> >> thresholds are
automatically managed by SPADS, plugins don't need to handle them. So basically,
plugins only need to check if C<tag> and/or C<pref> clan modes are enabled and
apply them to their balance algorithm.

C<$nbTeams> and C<$teamSize> are the target battle structue computed by SPADS.
The number of entities to balance is the number of entries in C<\%players> +
number of entries in C<\%bots>. The number of entities to balance is always
C<< > $nbTeams*($teamSize-1) >>, and C<< <= $nbTeams*$teamSize >>.

If the plugin is unable to balance the battle, it must not update C<\%players>
and C<\%bots>. The callback must return C<undef> or a negative value so that
SPADS knows it has to use another plugin or the internal balance algorithm
instead.

If the plugin is able to balance the battle, it can use two methods to transmit
the desired balance to SPADS (Python plugins can only use the second method):

The first method consists in updating directly the C<\%players> and C<\%bots>
hash references with the team and id information. Assigned player teams must be
written in C<< $players->{<playerName>}{battleStatus}{team} >>, and assigned
player ids must be written in C<< $players->{<playerName>}{battleStatus}{id} >>.
The C<\%bots> hash reference works the same way. The return value is the
unbalance indicator, defined as follows:
C<standardDeviationOfTeamSkills * 100 / averageTeamSkill>.

The second method consists in returning an array reference containing the
balance information instead of directly editing the C<\%players> and C<\%bots>
parameters. The returned array must contain 3 items: the unbalance indicator (as
defined in first method description above), the player assignation hash and the
bot assignation hash. The player assignation hash and the bot assignation hash
have exactly the same structure: the keys are the player/bot names and the
values are hashes containing C<team> and C<id> items with the corresponding
values for the  balanced battle.

=item C<canBalanceNow($self)>

This callback allows plugins to delay the battle balance operation. It is called
each time a battle balance operation is required (either automatic if
autoBalance is enabled, either manual if C<!balance> command is called). If the
plugin is ready for balance, it must return C<1>. Else, it can delay the
operation by returning C<0> (the balance algorithm won't be launched as long as
the plugin didn't return C<1>).

=item C<changeUserAccessLevel($self,$userName,\%userData,$isAuthenticated,$currentAccessLevel)>

This callback is called by SPADS each time it needs to get the access level of a
user. It allows plugins to overwrite this level. Don't call the
C<getUserAccessLevel($user)> function from this callback, or the program will be
locked in recursive loop! (and it would give you the same value as
C<$currentAccessLevel> anyway).

C<\%userData> is a reference to a hash containing the lobby data of the user

C<$isAuthenticated> indicates if the user has been authenticated (C<0>: lobby
server in LAN mode and not authenticated at autohost level, C<1>: authenticated by
lobby server only, C<2>: authenticated by autohost)

The callback must return the new access level value if changed, or C<undef> if
not changed.

=item C<commandRightsOverride($self,$lowerCaseCommandName,\@command,$source,$user,$effectiveUserAccessLevel,$userAccessLevel,\%requiredAccessLevels)>

This callback is called each time a SPADS command is called by a user, just
before checking the user access level requirements. It allows plugins to bypass
this check and implement their own logic to allow or disallow the command
execution. This callback is called before the L</preSpadsCommand> callback,
which can still be used to prevent the command execution later in the workflow
even though the C<commandRightsOverride> callback allowed it.

C<$lowerCaseCommandName> is the name of the command being called (in lowercase)

C<\@command> is an array reference containing the full command being called

C<$source> indicates the way the command was called (C<"pv">: private lobby
message, C<"battle">: battle lobby message, C<"chan">: master lobby channel
message, C<"game">: in game message)

C<$user> is the name of the user who called the command

C<$effectiveUserAccessLevel> is the effective access level of the user who
called the command (taking boss mode into account if applicable)

C<$userAccessLevel> is the original access level of the user who called the
command (ignoring boss mode)

C<\%requiredAccessLevels> is a reference to a hash containing the access levels
normally required to call the command in current context. The hash keys are
C<directLevel> for the access level required to call the command directly, and
C<voteLevel> for the access level required to call a vote for the command. The
values can be undefined or empty string when there is no access level associated
(i.e. the command cannot be called), or the corresponding required access level
value (integer).

The return value of the callback determines whether the default access level
requirements for the command must be bypassed. If an undefined value is
returned, the default behavior is applied (no bypass of access level
requirements). If a true value is returned, the access level requirements are
bypassed and the user is allowed to call the command directly. If a false value
is returned, the user is denied the right to call the command directly,
regardless of his access level.

=item C<delayShutdown($self)>

This callback is called by SPADS each time it needs to quit or restart. It
allows plugins to delay the shutdown operation, which can be useful to prevent
SPADS from exiting before a process forked by the plugin ends for example.

The callback must return a false value if SPADS can quit right now, or a true
value if SPADS must wait before exiting.

=item C<filterRotationMaps($self,\@rotationMaps)>

This callback is called by SPADS each time a new map must be picked up for
rotation. It allows plugins to remove some maps from the rotation maps list
just before the new map is picked up.

C<\@rotationMaps> is a reference to an array containing the names of the maps
currently allowed for rotation.

The callback must return a reference to a new array containing the filtered map
names.

=item C<fixColors($self,\%players,\%bots,\%battleStructure)>

This callback is called each time SPADS needs to fix the teams colors. It allows
plugins to replace the built-in color fixing algorithm.

C<\%players> is a reference to a hash containing the players currently in the
battle lobby. This hash is indexed by player names, and the values are
references to hashes containing following player data: C<team> (team number),
C<id> (id number) and C<color> (current color configured in lobby, i.e. a hash
containing keys C<"red">, C<"green">, C<"blue"> and whose values are numbers
between C<0> and C<255> included).

C<\%bots> is a reference to a hash containing the bots currently in the battle
lobby. This hash has the exact same structure as C<\%players>.

C<\%battleStructure> is a reference to a hash containing data concerning the
battle structure. This parameter is provided to plugins for ease of use but
actually these data are redundant with the data already provided in the two
previous parameters (the C<%players> and C<%bots> hashes), they are just
organized in a different way. The C<%battleStructure> hash is indexed by team
numbers. For each team number, the associated value is a reference to a hash
indexed by the ID numbers contained in the team. For each ID number, the
associated value is a reference to a hash containing the two following keys:
C<players> (the associated value is a reference to an array containing the names
of the players belonging to this ID) and C<bots> (the associated value is a
reference to an array containing the names of the AI bots belonging to this ID).

If the plugin is unable to fix colors, then it must return C<undef> so that
SPADS knows it has to use another plugin or the internal color fixing algorithm
instead.

If the plugin is able to fix the players and AI bots colors, then it must return
a reference to a hash containing all colors assignations, indexed by ID numbers.
The keys must be the ID numbers and the values are references to hash whose keys
are C<"red">, C<"green"> and C<"blue"> and values are the corresponding RGB
values (between C<0> and C<255> included) of the color assigned to the ID.

=item C<setMapStartBoxes($self,\@boxes,$mapName,$nbTeams,$nbExtraBox)>

This callback allows plugins to set map start boxes (for "Choose in game" start
position type).

C<\@boxes> is a reference to an array containing the start boxes definitions.
A start box definition is a string containing the box coordinates separated by
spaces, in following order: left, top, right, bottom (C<0,0> is top left corner
and C<200,200> is bottom right corner). If the array already contains box
definitions, it means SPADS already knows boxes for this map.

C<$mapName> is the name of the map for which start boxes are requested

C<$nbTeams> is the current number of teams configured (at least this number of
start boxes must be provided)

C<$nbExtraBox> is the number of extra box required. Usually this is C<0>, unless
a special game mode is enabled such as King Of The Hill.

If the plugin isn't able or doesn't need to provide/override start boxes, it must
not update the C<\@boxes> array. It must return C<0> so that SPADS knows it has
to check other plugins for possible start boxes.

If the plugin needs to provide/override start boxes, it can use two methods to
transmit the start box definitions (Python plugins can only use the second
method):

The first method consists in replacing the C<\@boxes> array content directly
with the new desired start box definitions. If other plugins should be allowed
to replace the start box definitions, the callback must return C<0>, else it
must return C<1>.

The second method consists in returning an array reference containing the new
start box definitions instead of directly updating the C<\@boxes> parameter. The
returned array must contain 2 items: the normal return value as first item (C<0>
to allow other plugins to replace the start boxes, or C<1> else), and an array
reference containg the new start box definitions as second item.

=item C<setVoteMsg($self,$reqYesVotes,$maxReqYesVotes,$reqNoVotes,$maxReqNoVotes,$nbRequiredManualVotes)>

This callback allows plugins to customize the vote status messages.

C<$reqYesVotes> is the total number of "yes" votes required for vote to pass (if
away-voters don't vote).

C<$reqNoVotes> is the total number of "no" votes required for vote to fail (if
away-voters don't vote).

C<$maxReqYesVotes> is the maximum total number of "yes" votes required for vote
to pass (if all away-voters come back and vote).

C<$maxReqNoVotes>  is the maximum total number of "no" votes required for vote
to fail (if all away-voters come back and vote).

C<$nbRequiredManualVotes> is the minimum number of manual votes required for
vote to be taken into account.

The callback must return a list containing following 2 elements: the lobby vote
message, and the in-game vote message (C<undef> values can be used to keep
default messages).

=item C<updateCmdAliases($self,\%aliases)>

This callback allows plugins to add new SPADS command aliases by adding new
entries in the C<\%aliases> hash reference. This hash is indexed by alias names
and the values are references to an array containing the associated command. For
example, a Perl plugin can add an alias "C<!cvmap ...>" for "C<!callVote map ...>"
like this: C<< $aliases->{cvmap}=['callVote','map'] >>

C<< "%<N>%" >> can be used as placeholders for original alias command
parameters. For example, a Perl plugin can add an alias "C<< !iprank <playerName> >>"
for "C<< !chrank <playerName> ip >>" like this:
C<< $aliases->{iprank}=['chrank','%1%','ip'] >>

Note for Python plugins: As Python plugins cannot modify the data structures
passed as parameters to the callbacks, an alternate way to implement this
callback is offered. Instead of modifying the C<aliases> dictionary directly,
the callback can return a new dictionary containing the alias entries which must
be added.

=item C<updatePlayerSkill($self,\%playerSkill,$accountId,$modName,$gameType)>

This callback is called by SPADS each time it needs to get or update the skill
of a player (on battle join, on game type change...). This allows plugins to
replace the built-in skill estimations (rank, TrueSkill...) with custom skill
estimations (ELO, Glicko ...).

C<\%playerSkill> is a reference to a hash containing the skill data of the
player. A Perl plugin can update the C<skill> entry as follows:
C<< $playerSkill->{skill}=<skillValue> >>. The skill uncertainty can also be
updated by plugins, by updating the C<sigma> entry as follows:
C<< $playerSkill->{sigma}=<skillUncertaintyValue> >>.

C<$accountId> is the account ID of the player for whom skill value is requested.

C<$modName> is the currently hosted MOD (example: C<"Balanced Annihilation
V7.72">)

C<$gameType> is the current game type (C<"Duel">, C<"Team">, C<"FFA"> or
C<"TeamFFA">)

The return value is the skill update status: C<0> (skill not updated by the
plugin), C<1> (skill updated by the plugin), C<2> (skill updated by the plugin
in degraded mode)

Note for Python plugins: As Python plugins cannot modify the data structures
passed as parameters to the callbacks, an alternate way to implement this
callback is offered. Instead of modifying the C<playerSkill> dictionary
directly, the callback can return a list containing the normal return value as
first item (described above), the new skill value as second item, and optionally
the new skill uncertainty value as third item.

=item C<updateGameStatusInfo($self,\%playerStatus,$accessLevel)>

This callback is called by SPADS for each player in game when the C<!status>
command is called, to allow plugins to update and/or add data which will be
presented to the user issuing the command.

C<\%playerStatus> is a reference to the hash containing current player status
data. A Perl plugin can update existing data or add new data in this hash. For
example: C<< $playerStatus->{myPluginData}=<myPluginValue> >>

C<$accessLevel> is the autohost access level of the user issuing the C<!status>
command.

The return value must be a reference to an array containing the names of the
status information updated or added by the plugin.

Note for Python plugins: As Python plugins cannot modify the data structures
passed as parameters to the callbacks, an alternate way to implement this
callback is offered. Instead of modifying the C<playerStatus> dictionary
directly, the callback can return a new dictionary containing the data to
add/modify in the C<playerStatus> dictionary.

=item C<updateStatusInfo($self,\%playerStatus,$accountId,$modName,$gameType,$accessLevel)>

This callback is called by SPADS for each player in the battle lobby when the
C<!status> command is called, to allow plugins to update and/or add data which
will be presented to the user issuing the command.

C<\%playerStatus> is a reference to the hash containing current player status
data. A Perl plugin can update existing data or add new data in this hash. For
example: C<< $playerStatus->{myPluginData}=<myPluginValue> >>

C<$accountId> is the account ID of the player for whom status data update is
requested.

C<$modName> is the currently hosted MOD (example: C<"Balanced Annihilation
V7.72">)

C<$gameType> is the current game type (C<"Duel">, C<"Team">, C<"FFA"> or
C<"TeamFFA">)

C<$accessLevel> is the autohost access level of the user issuing the C<!status>
command.

The return value must be a reference to an array containing the names of the
status information updated or added by the plugin.

Note for Python plugins: As Python plugins cannot modify the data structures
passed as parameters to the callbacks, an alternate way to implement this
callback is offered. Instead of modifying the C<playerStatus> dictionary
directly, the callback can return a new dictionary containing the data to
add/modify in the C<playerStatus> dictionary.

=back

=head2 Event loop callback

SPADS uses the asynchronous programming paradigm, so it is based on a main event
loop. The following callback is called during each iteration of this event loop:

=over 2

=item C<eventLoop($self)>

Warning: this callback is called very frequently (during each iteration of SPADS
main event loop), so performing complex operations here can be very intensive on
the CPU. It is recommended to use timers (refer to the L</addTimer> function)
instead for all time related operations (timeouts, scheduled actions, regular
serialization of persistent data to avoid data loss...). This callback shouldn't
be blocking, otherwise SPADS may become unstable.

=back

=head1 API FUNCTIONS

The API functions are implemented by SPADS core and can be called by SPADS
plugins (directly from Perl plugins, or via C<spads.[...]> from Python plugins).

=head2 Accessors

=over 2

=item C<getBosses()>

This accessor returns a reference to the hash containing the names of the bosses
in the battle lobby (if the hash is empty, the boss mode is disabled).

=item C<getConfMacros()>

This accessor returns a reference to the hash containing the configuration
macros used to (re)start SPADS.

=item C<getCurrentVote()>

This accessor returns a reference to a hash containing information regarding
votes.

If there is no vote in progress and the last vote succeeded, then the returned
hash is always empty.

If there is no vote in progress and the last vote failed, then the content of
the returned hash depends on the delay since the last vote ended. If the delay
is greater than the
L<reCallVoteDelay|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:reCallVoteDelay>,
then the returned hash is empty, else it contains the two following keys:

=over 3

=item * C<user>: the name of the user who started the last vote

=item * C<expireTime>: the time when the last vote failed (in UNIX timestamp
format)

=back

If there is a vote in progress, then the returned hash contains following keys:

=over 3

=item * C<user>: the name of the user who started the vote

=item * C<expireTime>: the time when the vote will timeout, in UNIX timestamp
format

=item * C<awayVoteTime>: the time when the automatic votes for away users (see
L<voteMode|http://planetspads.free.fr/spads/doc/spadsDoc_Preferences.html#pset:voteMode>
preference) will be taken into account, in UNIX timestamp format. This field is
reset to zero when the corresponding time is reached and votes for away users
are triggered.

=item * C<source>: the source of the message which started the vote (either
C<"pv">, C<"chan">, C<"game"> or C<"battle">)

=item * C<command>: a reference to an array containg the command being voted
(the first element is the command name, the other elements are the command
parameters)

=item * C<remainingVoters>: a reference to a hash whose keys are the names of
the players allowed to vote who didn't vote yet

=item * C<yesCount>: current number of "yes" votes

=item * C<noCount>: current number of "no" votes

=item * C<blankCount>: current number of "blank" votes

=item * C<awayVoters>: a reference to a hash whose keys are the names of the
players who auto-voted blank due to being away (see 
L<voteMode|http://planetspads.free.fr/spads/doc/spadsDoc_Preferences.html#pset:voteMode>
preference)

=item * C<manualVoters>: a reference to a hash whose keys are the names of the
players who voted manually, and the values are the actual votes (C<"yes">,
C<"no"> or C<"blank">)

=back

Note: An easy way to check if a vote is currently in progress consists in
calling C<getCurrentVote()> and checking if the returned hash contains the
C<command> key. If the hash contains the C<command> key then it means a vote is
in progress, else it means no vote is in progress.

=item C<getLobbyInterface()>

This accessor returns the instance of the
L<SpringLobbyInterface|https://github.com/Yaribz/SpringLobbyInterface> module
used by SPADS.

Following methods, called on the C<SpringLobbyInterface> object, can be useful
to plugins for accessing various lobby data:

=over 3

=item C<getUsers()>

This method returns a reference to a hash containing the data regarding all the
online users. The hash is indexed by player names and the values are references
to hashes with following content:

=over 4

=item * C<accountId>: the lobby account ID of the user

=item * C<country>: the country code of the user (2 characters)

=item * C<ip>: the IP address of the user, if known (C<undef> else)

=item * C<lobbyClient>: the name of the lobby client software used by the user

=item * C<status>: the lobby status of the user, which is itself a reference to
another hash, containing following content: C<access> (C<0>: normal user, C<1>:
moderator), C<away> (C<0>: active, C<1>: away), C<bot> (C<0>: human, C<1>: bot),
C<inGame> (C<0>: out of game, C<1>: in game), C<rank> (integer between C<0> and
C<7> included)

=back

Note 1: this method performs a deep copy of the data to prevent external code
from corrupting internal data. However it is also possible to read the same data
directly without triggering a deep copy by accessing the C<users> field of the
C<SpringLobbyInterface> object.

Note 2: if you need to retrieve users indexed by lobby account IDs instead of
names, you can access the C<accounts> field of the C<SpringLobbyInterface>
object. It contains a reference to a hash whose keys are the lobby account IDs
and values are the lobby user names.

=item C<getChannels()>

This method returns a reference to a hash containing the data regarding all the
lobby channels joined by SPADS. The hash is indexed by channel names and the
values are references to hashes with following content:

=over 4

=item * C<topic>: a reference to a hash with following content: C<author> (the
name of the user who set the topic), C<content> (the topic content)

=item * C<users>: a reference to a hash whose keys are the names of the users in
the lobby channel

=back

Note: this method performs a deep copy of the data to prevent external code from
corrupting internal data. However it is also possible to read the same data
directly without triggering a deep copy by accessing the C<channels> field of
the C<SpringLobbyInterface> object.

=item C<getBattles()>

This method returns a reference to a hash containing the data regarding all the
battle lobbies currently hosted on the lobby server. The hash is indexed by
battle ID and the values are references to hashes with following content:

=over 4

=item * C<engineName>: the name of the engine used by the battle lobby (usually
C<"spring">)

=item * C<engineVersion>: the version of the engine used by the battle lobby
(example: C<"105.0">)

=item * C<founder>: the name of the user who created the battle lobby

=item * C<ip>: the IP address used by the battle lobby for game hosting

=item * C<locked>: the lock status of the battle lobby (C<0>: unlocked, C<1>:
locked)

=item * C<map>: the map currently selected in the battle lobby

=item * C<mapHash>: the hash of the map currently selected in the battle lobby
(computed by the unitsync library)

=item * C<maxPlayers>: the battle lobby size (maximum number of players who can
be in the battle lobby, ignoring spectators)

=item * C<mod>: the mod (game name) used by the battle lobby

=item * C<natType>: the type of NAT traversal method used by the host (C<0>:
none, C<1>: hole punching, C<2>: fixed source ports)

=item * C<nbSpec>: the number of spectators currently in the battle lobby

=item * C<passworded>: the password status of the battle lobby (C<0>: not
password protected, C<1>: password protected)

=item * C<port>: the port used by the battle lobby for game hosting

=item * C<rank>: the minimum rank limit used by the battle lobby

=item * C<title>: the description of the battle lobby

=item * C<userList>: a reference to an array containing the names of the users
currently in the battle lobby

=back

Note: this method performs a deep copy of the data to prevent external code from
corrupting internal data. However it is also possible to read the same data
directly without triggering a deep copy by accessing the C<battles> field of the
C<SpringLobbyInterface> object.

=item C<getBattle()>

This method returns a reference to a hash containing the data regarding the
battle lobby currently hosted by SPADS. This hash has following content:

=over 4

=item * C<battleId>: the battle ID of the battle lobby

=item * C<botList>: a reference to an array containing the names of the AI bots
currently in the battle lobby

=item * C<bots>: a reference to a hash containing the data regarding the AI bots
currently in the battle lobby. This hash is indexed by AI bot names and the
values are references to hashes with following content: C<aiDll> (details
regarding the AI bot, usually the AI name and version, or the AI DLL),
C<battleStatus> (data representing the status of the AI bot in the battle lobby,
see BATTLESTATUS hash description below), C<color> (data specifying the team
color of the AI bot using RGB model, see COLOR hash description below), C<owner>
(name of the user hosting the AI bot)

=item * C<restrictedUnits>: a reference to a hash whose keys are the names of the
game units currently restricted, and values are the corresponding unit limit.

=item * C<modHash>: the hash of the mod (game) used by the battle lobby

=item * C<password>: the password used to protect the battle lobby (C<"*"> if no
password is set)

=item * C<scriptTags>: a reference to a hash containing all the script tags (in
lower case) and their associated values (used to generate the start script)

=item * C<startRects>: a reference to a hash containing the start box
definitions. This hash is indexed by box numbers and the values are references
to hashes containing the box coordinates (C<top>, C<left>, C<bottom> and
C<right>) in the C<0-200> range (C<0,0> is the top left corner and C<200,200> is
the bottom right corner).

=item * C<users>: a reference to a hash containing the data regarding the users
currently in the battle lobby. This hash is indexed by user names and the values
are references to hashes with following content: C<battleStatus> (data
representing the status of the player in the battle lobby, see BATTLESTATUS hash
description below), C<color> (data specifying the team color of the player using
RGB model, see COLOR hash description below), C<ip> (IP address of the user if
known, C<undef> else), C<port> (client port of the user if known, C<undef>
else), and optionally C<scriptPass> if the client provided a script password
when joining the battle lobby.

=back

BATTLESTATUS hash description:

=over 4

=item * C<bonus>: resource bonus value (integer in C<0-100> range, C<0> means no
bonus)

=item * C<id>: player team number (starting at C<0>)

=item * C<mode>: player/spectator mode (C<0>: spectator, C<1>: player)

=item * C<ready>: ready state (C<0>: not ready, C<1>: ready)

=item * C<side>: game faction number

=item * C<sync>: synchronization status (C<0>: unsynchronized, C<1>:
synchronized)

=item * C<team>: ally team number (starting at C<0>)

=back

COLOR hash description:

=over 4

=item * C<red>: red component intensity (integer in C<0-255> range)

=item * C<green>: green component intensity (integer in C<0-255> range)

=item * C<blue>: blue component intensity (integer in C<0-255> range)

=back

Note: this method performs a deep copy of the data to prevent external code from
corrupting internal data. However it is also possible to read the same data
directly without triggering a deep copy by accessing the C<battle> field of the
C<SpringLobbyInterface> object.

=back

=item C<getLobbyState()>

This accessor returns an integer describing the current lobby state. The
 corresponding constants are provided to ease lobby state handling/comparisons,
as listed below:

=over 4

=item * C<0> - C<LOBBY_STATE_DISCONNECTED> (disconnected from lobby server)

=item * C<1> - C<LOBBY_STATE_CONNECTING> (connecting to lobby server)

=item * C<2> - C<LOBBY_STATE_CONNECTED> (connected to lobby server but not
logged in yet)

=item * C<3> - C<LOBBY_STATE_LOGGED_IN> (logged in but not synchronized yet)

=item * C<4> - C<LOBBY_STATE_SYNCHRONIZED> (synchronized, i.e all the commands
describing the initial state of the lobby have been received from server)

=item * C<5> - C<LOBBY_STATE_OPENING_BATTLE> (opening battle)

=item * C<6> - C<LOBBY_STATE_BATTLE_OPENED> (battle opened)

=back

Perl plugins can use these constants directly in the plugin code, like this for
example:

  if(getLobbyState() >= LOBBY_STATE_CONNECTED) {
    slog("SPADS is connected to lobby server",L_NOTICE);
  }

Python plugins must import them using the C<:lobbyState> export tag from main
SPADS namespace, like this for example (refer to the L</import_constants>
function for more details):

=for highlighter python

  class MyPlugin:

      def __init__(self,context):
          spads.import_constants('main',':lobbyState')

  [...]

      if spads.getLobbyState() >= LOBBY_STATE_CONNECTED:
          spads.slog("SPADS is connected to lobby server",L_NOTICE)

=for highlighter

=item C<getPluginList()>

This accessor returns a reference to an array containing the names of the
plugins currently loaded (in load order).

=item C<getRunningBattle()>

This accessor returns a reference to a hash representing the state of the battle
lobby hosted by SPADS when the game currently running was launched. This is
useful to find the actual characteristics of the currently running game (battle
structure, settings...), because things might have changed in the battle lobby
since the game started (players joined/left, map changed...) so the current
battle lobby data aren't necessarily consistent with the game currently running.

If no game is in progress, this hash is empty.

If a game is in progress, the hash contains the same data as the data returned
by both the L</getBattle()> and L</getBattles()> methods of the
C<SpringLobbyInterface> object when the game was launched (for the
L</getBattles> data, only the data regarding the battle lobby hosted by SPADS
are included in the hash).

=item C<getSpadsConf()>

This accessor returns a reference to a hash containing current effective main
SPADS configuration, which includes both the L<global settings|http://planetspads.free.fr/spads/doc/spadsDoc_GlobalSettings.html>
and the L<preset settings|http://planetspads.free.fr/spads/doc/spadsDoc_PresetSettings.html>.
The hash keys are the setting names, and the values are the corresponding
current effective values.

Usage example:

  my $r_spadsConf = getSpadsConf();
  my $lobbyLogin = $r_spadsConf->{lobbyLogin};
  my $currentMap = $r_spadsConf->{map};
  slog("Autohost name is $lobbyLogin, current map is $currentMap",L_NOTICE);

=for highlighter python

  spadsConf = spads.getSpadsConf()
  lobbyLogin = spadsConf['lobbyLogin']
  currentMap = spadsConf['map']
  spads.slog(f'Autohost name is {lobbyLogin}, current map is {currentMap}',L_NOTICE)

=for highlighter

Note 1: This accessor should only be used for reading the configuration, not for
modifying it. Modifying the hash returned by this accessor will not work as
expected. Refer to the L</updateSetting> function if you want to update current
SPADS configuration in memory.

Note 2: This accessor returns only a small part of SPADS configuration. If
access to data regarding hosting configuration, battle configuration, available
presets, etc., is required, then the full SPADS configuration must be retrieved
using the L</getSpadsConfFull> function.

=item C<getSpadsConfFull()>

This accessor returns the instance of the C<SpadsConf> module used by SPADS,
containing the full configuration loaded from all SPADS configuration files.
Following fields, in particular, are available from this object and can be
useful to plugins:

=over 3

=item * C<conf> : reference to a hash containing current effective main SPADS
configuration (exact same data as returned by the L</getSpadsConf> function).

=item * C<values> : reference to a hash containing the allowed values for the
L<preset settings|http://planetspads.free.fr/spads/doc/spadsDoc_PresetSettings.html>.
The hash keys are the preset setting names, and the values are references to
array containing the corresponding list of allowed values in current preset (the
first value of the list is always the default value for the setting in current
preset). Note: some settings allow specifying permitted values as number ranges
or regular expressions, consequently it is recommended to use the
L</isSettingValueAllowed> function if the goal is to check whether a value is
permitted. Usage example:

  my $spadsConfFull = getSpadsConfFull();
  my $allowedPresets = join(',', @{$spadsConfFull->{values}{preset}});
  slog("Following presets are currently allowed: $allowedPresets",L_NOTICE);

=for highlighter python

  spadsConfFull = spads.getSpadsConfFull()
  allowedPresets = ','.join(spadsConfFull.values['preset'])
  spads.slog(f'Following presets are currently allowed: {allowedPresets}',L_NOTICE)

=for highlighter

=item * C<presets> : reference to a hash containing the presets definitions, as
declared in the C<spads.conf> file. The hash keys are the preset names, and the
values are references to hash associating the settings defined in this preset
with references to array containing the corresponding list of allowed values
(the first value of the list is always the default value for the setting in the
preset). Note: This hash actually also contains the global settings, stored as
if they were declared in a preset having an empty name. Usage example:

  my $spadsConfFull = getSpadsConfFull();
  my $r_presetDeclarations = $spadsConfFull->{presets};
  foreach my $presetName (keys %{$r_presetDeclarations}) {
    next if($presetName eq '');  # skip global settings
    slog("Preset $presetName is declared in SPADS configuration",L_NOTICE);
    my $r_presetDefinition = $r_presetDeclarations->{$presetName};
    if(exists $r_presetDefinition->{teamSize}) {
      my $defaultTeamSizeInPreset = $r_presetDefinition->{teamSize}[0];
      slog("--> this preset has a default teamSize value of $defaultTeamSizeInPreset",L_NOTICE);
    }else{
      slog("--> this preset doesn't alter teamSize setting",L_NOTICE);
    }
  }

=for highlighter python

  spadsConfFull = spads.getSpadsConfFull()
  presetDeclarations = spadsConfFull.presets
  for presetName in presetDeclarations:
      if not presetName:
          continue  # skip global settings
      spads.slog(f'Preset {presetName} is declared in SPADS configuration',L_NOTICE);
      presetDefinition = presetDeclarations[presetName]
      if "teamSize" in presetDefinition:
          defaultTeamSizeInPreset = presetDefinition["teamSize"][0]
          spads.slog(f'--> this preset has a default teamSize value of {defaultTeamSizeInPreset}',L_NOTICE)
      else:
          spads.slog("--> this preset doesn't alter teamSize setting",L_NOTICE)

=for highlighter

=item * C<presetsAttributes> : reference to a hash containing the presets
attributes. The hash keys are the names of the presets that have attributes, and
the values are references to hash associating the attributes names with the
corresponding values. Usage example:

  my $spadsConfFull = getSpadsConfFull();
  my $r_presetAttributes = $spadsConfFull->{presetsAttributes};
  foreach my $presetName (keys %{$r_presetAttributes}) {
    my $r_attributes = $r_presetAttributes->{$presetName};
    my $presetAttributes = join(', ', map {"$_:$r_attributes->{$_}"} (keys %{$r_attributes}) );
    slog("Preset $presetName has following attributes: $presetAttributes",L_NOTICE);
  }

=for highlighter python

  spadsConfFull = spads.getSpadsConfFull()
  presetsAttributes = spadsConfFull.presetsAttributes
  for presetName in presetsAttributes:
      attributes = presetsAttributes[presetName]
      presetAttributes = ', '.join(map(lambda x: f'{x}:{attributes[x]}', attributes))
      spads.slog(f'Preset {presetName} has following attributes: {presetAttributes}',L_NOTICE)

=for highlighter

=item * C<hSettings> : reference to a hash containing the current values of the
L<hosting settings|http://planetspads.free.fr/spads/doc/spadsDoc_HostingSettings.html>.
The hash keys are the names of the hosting settings, and the values are the
current corresponding values. Note: these values aren't necessarily the
currently effective values, but rather the target values, that may be pending.
This is because hosting settings cannot be changed without closing and
re-opening the battle lobby (aka re-hosting). SPADS only does this automatically
when the battle lobby is empty, so there can be a delay before the target values
are actually applied. The reliable way to identify currently effective hosting
setting values is to to check the parameters of the battle lobby currently
hosted by SPADS. Usage example:

  my $spadsConfFull = getSpadsConfFull();
  my $r_hostingSettings = $spadsConfFull->{hSettings};
  my $targetMaxPlayers = $r_hostingSettings->{maxPlayers};
  
  if(getLobbyState() >= LOBBY_STATE_BATTLE_OPENED) {
    my $lobbyInterface = getLobbyInterface();
    my $battleId = $lobbyInterface->getBattle()->{battleId};
    my $r_battleData = $lobbyInterface->getBattles()->{$battleId};
    my $effectiveMaxPlayers = $r_battleData->{maxPlayers};
    if($targetMaxPlayers == $effectiveMaxPlayers) {
      slog("maxPlayers value is $targetMaxPlayers",L_NOTICE);
    }else{
      slog("Target maxPlayers value is $targetMaxPlayers",L_NOTICE);
      slog("Effective maxPlayers value is $effectiveMaxPlayers",L_NOTICE);
      slog('=> rehost needed to apply target maxPlayers value',L_NOTICE);
    }
  }else{
    slog("maxPlayers value is $targetMaxPlayers, but battle lobby is closed",L_NOTICE);
  }

=for highlighter python

  spads.import_constants('main',':lobbyState')

  [...]

  spadsConfFull = spads.getSpadsConfFull()
  hostingSettings = spadsConfFull.hSettings
  targetMaxPlayers = hostingSettings["maxPlayers"]
  
  if spads.getLobbyState() >= LOBBY_STATE_BATTLE_OPENED:
      lobbyInterface = spads.getLobbyInterface()
      battleId = lobbyInterface.getBattle()["battleId"]
      battleData = lobbyInterface.getBattles()[battleId]
      effectiveMaxPlayers = battleData["maxPlayers"]
      if targetMaxPlayers == effectiveMaxPlayers:
          spads.slog(f"maxPlayers value is {targetMaxPlayers}",L_NOTICE)
      else:
          spads.slog(f"Target maxPlayers value is {targetMaxPlayers}",L_NOTICE)
          spads.slog(f"Effective maxPlayers value is {effectiveMaxPlayers}",L_NOTICE)
          spads.slog("=> rehost needed to apply target maxPlayers value",L_NOTICE)
  else:
      spads.slog(f"maxPlayers value is {targetMaxPlayers}, but battle lobby is closed",L_NOTICE)

=for highlighter

=item * C<hValues> : reference to a hash containing the allowed values for the
L<hosting settings|http://planetspads.free.fr/spads/doc/spadsDoc_HostingSettings.html>.
Data structure is identical to that of the C<values> field, but applied to
hosting settings instead of preset settings. Usage example:

  my $spadsConfFull = getSpadsConfFull();
  my $allowedMaxPlayers = join(',', @{$spadsConfFull->{hValues}{maxPlayers}});
  slog("Currently allowed values for maxPlayers hosting setting: $allowedMaxPlayers",L_NOTICE);

=for highlighter python

  spadsConfFull = spads.getSpadsConfFull()
  allowedMaxPlayers = ','.join(spadsConfFull.hValues['maxPlayers'])
  spads.slog(f'Currently allowed values for maxPlayers hosting setting: {allowedMaxPlayers}',L_NOTICE)

=for highlighter

=item * C<hPresets> : reference to a hash containing the hosting presets
definitions, as declared in the C<hostingPresets.conf> file. The hash keys are
the hosting preset names, and the values are references to hash associating the
hosting settings defined in this preset with references to array containing the
corresponding list of allowed values (the first value of the list is always the
default value for the setting in the preset). Usage example:

  my $spadsConfFull = getSpadsConfFull();
  my $r_hPresetDeclarations = $spadsConfFull->{hPresets};
  foreach my $hPresetName (keys %{$r_hPresetDeclarations}) {
    next if($hPresetName eq '');  # there is no global hosting settings
    slog("Checking hosting preset $hPresetName ...",L_NOTICE);
    my $r_hPresetDefinition = $r_hPresetDeclarations->{$hPresetName};
    if(exists $r_hPresetDefinition->{maxPlayers}) {
      my $allowedMaxPlayers = join(',', @{$r_hPresetDefinition->{maxPlayers}});
      slog("--> allowed values for maxPlayers hosting setting: $allowedMaxPlayers",L_NOTICE);
    }else{
      slog('--> maxPlayers hosting setting is unaltered by this hosting preset',L_NOTICE);
    }
  }

=for highlighter python

  spadsConfFull = spads.getSpadsConfFull()
  hPresetDeclarations = spadsConfFull.hPresets
  for hPresetName in hPresetDeclarations:
      if not hPresetName:
          continue  # there is no global hosting settings
      spads.slog(f'Checking hosting preset {hPresetName} ...',L_NOTICE)
      hPresetDefinition = hPresetDeclarations[hPresetName]
      if "maxPlayers" in hPresetDefinition:
          allowedMaxPlayers = ','.join(hPresetDefinition['maxPlayers'])
          spads.slog(f'--> allowed values for maxPlayers hosting setting: {allowedMaxPlayers}',L_NOTICE)
      else:
          spads.slog(f'--> maxPlayers hosting setting is unaltered by this hosting preset',L_NOTICE)

=for highlighter

=item * C<hPresetsAttributes> : reference to a hash containing the hosting
presets attributes. The hash keys are the names of the hosting presets that have
attributes, and the values are references to hash associating the attributes
names with the corresponding values. Refer to the C<presetAttributes> field
description for a usage example of a similar field.

=item * C<bSettings> : reference to a hash containing the current values of the
L<battle settings|http://planetspads.free.fr/spads/doc/spadsDoc_BattleSettings.html>.
The hash keys are the names of the battle settings, and the values are the
current corresponding values. Note 1: battle settings can contain game specific
settings (aka "modoptions") and/or map specific settings (aka "mapoptions").
This happens when the value of such settings has been explicitly set (manually
or through a battle preset) instead of relying on the default value provided by
the game or map. Note 2: battle settings are case insensitive, they are always
stored in lowercase. Usage example:

  my $spadsConfFull = getSpadsConfFull();
  my $r_battleSettings = $spadsConfFull->{bSettings};
  slog("Current start position type is: $r_battleSettings->{startpostype}",L_NOTICE);
  if(exists $r_battleSettings->{maxspeed}) {
    slog("The maxspeed modoption has been explicitly set to $r_battleSettings->{maxspeed}",L_NOTICE);
  }else{
    slog('The default value defined by the game is used for the maxspeed modoption',L_NOTICE);
  }

=for highlighter python

  spadsConfFull = spads.getSpadsConfFull()
  battleSettings = spadsConfFull.bSettings
  spads.slog(f'Current start position type is: {battleSettings["startpostype"]}',L_NOTICE)
  if 'maxspeed' in battleSettings:
      spads.slog(f'The maxspeed modoption has been explicitly set to {battleSettings["maxspeed"]}',L_NOTICE)
  else:
      spads.slog('The default value defined by the game is used for the maxspeed modoption',L_NOTICE)

=for highlighter

=item * C<bValues> : reference to a hash containing the allowed values for the
L<battle settings|http://planetspads.free.fr/spads/doc/spadsDoc_BattleSettings.html>.
Data structure is identical to that of the C<values> field, but applied to
battle settings instead of preset settings. Both notes detailed in C<bSettings>
field description also apply for this field. Usage example:

  my $spadsConfFull = getSpadsConfFull();
  my $r_battleValues = $spadsConfFull->{bValues};
  my $allowedStartPosTypeValues = join(',', @{$r_battleValues->{startpostype}});
  slog("Allowed values for StartPosType battle setting: $allowedStartPosTypeValues",L_NOTICE);
  if(exists $r_battleValues->{maxspeed}) {
    my $allowedMaxSpeedValues = join(',', @{$r_battleValues->{maxspeed}});
    slog("Allowed values for maxSpeed modoption (defined by battle preset): $allowedMaxSpeedValues",L_NOTICE);
  }else{
    slog('Allowed values for maxSpeed modoption are the default allowed values from the game',L_NOTICE);
  }

=for highlighter python

  spadsConfFull = spads.getSpadsConfFull()
  battleValues = spadsConfFull.bValues
  allowedStartPosTypeValues = ','.join(battleValues['startpostype'])
  spads.slog(f'Allowed values for StartPosType battle setting: {allowedStartPosTypeValues}',L_NOTICE)
  if 'maxspeed' in battleValues:
      allowedMaxSpeedValues = ','.join(battleValues['maxspeed'])
      spads.slog('Allowed values for maxSpeed modoption (defined by battle preset): '
                 + allowedMaxSpeedValues,L_NOTICE)
  else:
      spads.slog('Allowed values for maxSpeed modoption are the default allowed values from the game',L_NOTICE)

=for highlighter

=item * C<bPresets> : reference to a hash containing the battle presets
definitions, as declared in the C<battlePresets.conf> file. The hash keys are
the battle preset names, and the values are references to hash associating the
battle settings defined in this preset with references to array containing the
corresponding list of allowed values (the first value of the list is always the
default value for the setting in the preset). Both notes detailed in
C<bSettings> field description also apply for this field. Usage example:

  my $spadsConfFull = getSpadsConfFull();
  my $r_bPresetDeclarations = $spadsConfFull->{bPresets};
  foreach my $bPresetName (keys %{$r_bPresetDeclarations}) {
    next if($bPresetName eq '');  # there is no global battle settings

    slog("Checking battle preset $bPresetName ...",L_NOTICE);
    my $r_bPresetDefinition = $r_bPresetDeclarations->{$bPresetName};

    if(exists $r_bPresetDefinition->{startpostype}) {
      my $allowedStartPosTypeValues = join(',', @{$r_bPresetDefinition->{startpostype}});
      slog("--> allowed values for StartPosType battle setting: $allowedStartPosTypeValues",L_NOTICE);
    }else{
      slog('--> StartPosType battle setting is unaltered by this battle preset',L_NOTICE);
    }

    if(exists $r_bPresetDefinition->{maxspeed}) {
      my $allowedMaxSpeedValues = join(',', @{$r_bPresetDefinition->{maxspeed}});
      slog("--> allowed values for MaxSpeed modoption: $allowedMaxSpeedValues",L_NOTICE);
    }else{
      slog('--> MaxSpeed modoption is unaltered by this battle preset',L_NOTICE);
    }
  }

=for highlighter python

  spadsConfFull = spads.getSpadsConfFull()
  bPresetDeclarations = spadsConfFull.bPresets
  for bPresetName in bPresetDeclarations:
      if not bPresetName:
          continue  # there is no global battle settings

      spads.slog(f'Checking battle preset {bPresetName} ...',L_NOTICE)
      bPresetDefinition = bPresetDeclarations[bPresetName]

      if 'startpostype' in bPresetDefinition:
          allowedStartPosTypeValues = ','.join(bPresetDefinition['startpostype'])
          spads.slog(f'--> allowed values for StartPosType battle setting: {allowedStartPosTypeValues}',L_NOTICE)
      else:
          spads.slog(f'--> StartPosType battle setting is unaltered by this battle preset',L_NOTICE)

      if 'maxspeed' in bPresetDefinition:
          allowedMaxSpeedValues = ','.join(bPresetDefinition['maxspeed'])
          spads.slog(f'--> allowed values for MaxSpeed modoption: {allowedMaxSpeedValues}',L_NOTICE)
      else:
          spads.slog(f'--> MaxSpeed modoption is unaltered by this battle preset',L_NOTICE)

=for highlighter

=item * C<bPresetsAttributes> : reference to a hash containing the battle
presets attributes. The hash keys are the names of the battle presets that have
attributes, and the values are references to hash associating the attributes
names with the corresponding values. Refer to the C<presetAttributes> field
description for a usage example of a similar field.

=item * C<help> : reference to a hash containing help data for all core SPADS
commands. The hash keys are the command names (in lower case), and the values
are references to array whose first element is the main command usage info
formatted as C<!commandName paramNames... - generic command description>, and
remaining elements are optional usage examples formatted as
C<"!commandName specificParamValues..." specific behavior description>.

=item * C<pluginsConf> : reference to a hash containing the full configuration
of all the configurable plugins currently loaded. The hash keys are the plugin
names, and the values are references to hash containing following entries:
C<conf>, C<values>, C<presets>, C<help>. These entries work exactly the same way
as those of the top level, except they hold the plugin configuration instead of
core SPADS configuration. Note: the C<conf> entry contains the same data as
returned by the L</getPluginConf> plugin API function.

=item * C<maps> : reference to a hash containing the names of the allowed local
maps (i.e. maps with archive file present in one of the engine data directories,
filtered according to L<current selected map list|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#set:mapList>).
The keys are the map numbers (as returned by the unitsync library) and the
values are the corresponding map names. Note: map numbers aren't necessarily
contiguous, as some of them can be filtered out by current map list.

=item * C<ghostMaps> : reference to a hash containing the names of the allowed
"ghost" maps (i.e. maps with known hash but not stored locally on the server,
filtered according to L<current selected map list|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#set:mapList>).
The keys are the map names and the values are the corresponding map hashes.

=back

=item C<getSpringInterface()>

This accessor returns the instance of the
L<SpringAutoHostInterface|https://github.com/Yaribz/SpringAutoHostInterface>
module used by SPADS.

Following methods, called on the C<SpringAutoHostInterface> object, can be
useful for plugins to retrieve various data about the game in progress:

=over 3

=item C<getState()>

This method returns an integer describing the current game server state. The
corresponding constants are provided to ease game state handling/comparisons,
as listed below:

=over 4

=item * C<0> - C<SRV_STATE_NOT_RUNNING> (server is not running)

=item * C<1> - C<SRV_STATE_SERVER_STARTED> (server is running but game has not
started)

=item * C<2> - C<SRV_STATE_GAME_STARTED> (game has started)

=item * C<3> - C<SRV_STATE_GAME_OVER> (game is over but server is still running)

=back

To use these constants, plugins must import the C<:srvState> export tag from the
C<SpringAutoHostInterface> module, like this for example:

  use SpringAutoHostInterface ':srvState';

  [...]

    if(getSpringInterface()->getState() == SRV_STATE_GAME_STARTED) {
      slog("A game is in progress",L_NOTICE);
    }

=for highlighter python

  class MyPlugin:

      def __init__(self,context):
          spads.import_constants('SpringAutoHostInterface',':srvState')

  [...]

      if spads.getSpringInterface().getState() == SRV_STATE_GAME_STARTED:
          spads.slog("A game is in progress",L_NOTICE)

=for highlighter

=item C<getPlayerName($playerNum)>

This methods retrieves the player name corresponding to the player number
C<$playerNum>, or C<undef> if the player number is not attributed to any in-game
player.

Player numbers are the internal identifiers used at game server side. Most of
the network messages passing through the autohost interface use these
identifiers rather than player names, so this accessor can be useful to resolve
them back to player names (as shown in the documentation of the
L</addSpringCommandHandler> handler management function).

=item C<getPlayer($playerName)>

This methods retrieves a reference to a hash containing the internal in-game
data associated with the player whose name is C<$playerName>, or a reference to
an empty hash if the player is not found.

The returned hash contains following key/value pairs if the player is found:

=over 4

=item * C<name>: the name of the player

=item * C<playerNb>: the internal player number used by the game server to
identify the player

=item * C<disconnectCause>: a numerical value describing the state of the
player's connection (see "C<disconnectCause> values" below)

=item * C<ready>: a numerical value describing the ready state of the player
(see "C<ready> values" below)

=item * C<lost>: a boolean indicating whether the player has lost/resigned or is
still playing

=item * C<version>: a string containing the engine version used by the player

=item * C<address>: a string containing the IP address of the player

=item * C<winningAllyTeams>: a reference to an array containing the list of the
ally team numbers the player has declared as winning in his game over message,
or C<undef> if the player has not sent any game over message yet.

=back

Note for Perl plugins: Special care must be taken to not modify the returned
data, as doing so would likely compromise the consistency of the object's
internal state and lead to instability. Python plugins aren't concerned as they
always receive a copy of the original data.

C<disconnectCause> values:

=over 4

=item * C<-2> - C<CLI_STATE_LOADING> (client is connecting and/or catching-up a
game in progress)

=item * C<-1> - C<CLI_STATE_CONNECTED> (client is connected)

=item * C<0> - C<CLI_STATE_CONNECTION_LOST> (client connection lost / timeout)

=item * C<1> - C<CLI_STATE_LEFT> (client has disconnected)

=item * C<2> - C<CLI_STATE_KICKED> (client has been kicked)

The corresponding constants are provided to ease player connection status
handling/comparisons. To use these constants, plugins must import the
C<:cliState> export tag from the C<SpringAutoHostInterface> module, like this
for example:

  use SpringAutoHostInterface ':cliState';

  [...]

    my $r_playerData=getSpringInterface()->getPlayer('joe');
    if(%{$r_playerData} && $r_playerData->{disconnectCause} == CLI_STATE_KICKED) {
      slog("Joe has been kicked !",L_NOTICE);
    }

=for highlighter python

  class MyPlugin:

      def __init__(self,context):
          spads.import_constants('SpringAutoHostInterface',':cliState')

  [...]

      playerData = spads.getSpringInterface().getPlayer('joe')
      if playerData and playerData["disconnectCause"] == CLI_STATE_KICKED:
          spads.slog("Joe has been kicked !",L_NOTICE)

=for highlighter

=back

C<ready> values:

=over 4

=item * C<-1> - C<RDY_STATE_NOT_PLACED> (player has not selected start position
yet)

=item * C<0> - C<RDY_STATE_PLACED> (player has selected a start position but is
not ready yet)

=item * C<1> - C<RDY_STATE_READY_BY_ENGINE> (player has been set ready by the
generic code from game engine)

=item * C<2> - C<RDY_STATE_READY_BY_LUA> (player has been set ready by the
game-specific Lua code)

The corresponding constants are provided to ease player ready status
handling/comparisons. To use these constants, plugins must import the
C<:rdyState> export tag from the C<SpringAutoHostInterface> module, like this
for example:

  use SpringAutoHostInterface ':rdyState';

  [...]

    my $r_playerData=getSpringInterface()->getPlayer('joe');
    if(%{$r_playerData} && $r_playerData->{ready} > RDY_STATE_PLACED) {
      slog("Joe is ready !",L_NOTICE);
    }

=for highlighter python

  class MyPlugin:

      def __init__(self,context):
          spads.import_constants('SpringAutoHostInterface',':rdyState')

  [...]

      playerData = spads.getSpringInterface().getPlayer('joe')
      if playerData and playerData["ready"] > RDY_STATE_PLACED:
          spads.slog("Joe is ready !",L_NOTICE)

=for highlighter

=back

=item C<getPlayerByNum($playerNum)>

This methods returns exactly the same data as the L</getPlayer> method, but it
takes a player number as parameter instead of a player name.

Note for Perl plugins: Special care must be taken to not modify the returned
data, as doing so would likely compromise the consistency of the object's
internal state and lead to instability. Python plugins aren't concerned as they
always receive a copy of the original data.

=item C<getPlayers()>

This method returns a reference to a hash containing the data regarding all the
players in the game (including spectators). The hash is indexed by player
numbers and the values are references to hashes containing the same data as
returned by the L</getPlayer> method.

Note: this method performs a deep copy of the data to prevent external code from
corrupting internal data. However it is also possible to read the same data
directly without triggering a deep copy by accessing the C<players> field of the
C<SpringAutoHostInterface> object.

=item C<getPlayersByNames()>

This method returns the same data as the L</getPlayers> method, except it is
indexed by player names instead of player numbers.

Note: this method performs a deep copy of the data to prevent external code from
corrupting internal data.

=back

=item C<getSpringPid()>

This accessor returns the process identifier (PID) associated to the currently
running engine process, or C<0> if the game server is not running.

=item C<getSpringServerType()>

This accessor returns the type of engine (string) used by SPADS according to
current configuration: either C<dedicated> or C<headless>. C<dedicated> is the
lightest type of game server engine, which basically just forwards network
packets (i.e. graphics and game simulation are not computed). The C<headless>
engine type computes game simulation in addition to forwarding network packets
(i.e. only graphics are stripped off). Note: C<headless> requires much more
CPU/memory and doesn't support "ghost maps", but it allows running AI bots and
LUA scripts on server side.

=item C<getTimestamps()>

This accessor returns a reference to a hash containing all the timestamps used
by SPADS for its internal processing and automated/scheduled tasks. The keys are
the timestamp names, and the values are the corresponding unix timestamps (i.e.
number of non-leap seconds since epoch). Here are the timestamps included in the
hash:

=over 3

=item * C<advert> : latest broadcast of the advert message in the battle lobby
(see L<advertMsg|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#set:advertMsg>
setting). Initial value: SPADS startup timestamp

=item * C<archivesCheck> : latest check of engine archive files for automatic
reloading (see L<autoReloadArchivesMinDelay|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:autoReloadArchivesMinDelay>
setting). Initial value: C<0>

=item * C<archivesLoad> : latest triggering of the archives reloading process.
Initial value: C<0>

=item * C<archivesLoadFull> : latest triggering of the archives reloading
process in "full" mode (i.e. not in "game only" mode). Initial value: C<0>

=item * C<autoBalance> : latest automatic team balancing operation (see
L<autoBalance|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#set:autoBalance>
setting). Initial value: C<0>

=item * C<autoForcePossible> : time when current pending game was detected as
being eligible for forced start. This field is reset to C<0> every time the game
server is launched. As soon as SPADS detects that the game could be force
started (i.e. all game participants joined game and are ready), this field is
set to current timestamp. If the game cannot be force started (i.e. AI bots are
present or a user with undefined battle status was in lobby when game started),
this field is set to C<-1>. When the game is force started, this field is set to
C<-2>. Initial value: C<0>

=item * C<autoHostStart> : SPADS startup timestamp

=item * C<autoRestartCheck> : latest time a check to determine whether SPADS
must be automatically restarted to apply updates was performed (see
L<autoRestartForUpdate|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:autoRestartForUpdate>
setting). Initial value: C<0>

=item * C<autoRestore> : latest time a change occurred in SPADS configuration or
a player left the battle lobby while current configuration is not the default
one. This field is reset to C<0> when default preset is applied. This is used to
determine when default preset must be restored while battle lobby is empty (see
L<restoreDefaultPresetDelay|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:restoreDefaultPresetDelay>).
Initial value: C<0>

=item * C<autoStop> : time at which game server should be automatically stopped
according to the L<autoStop|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#set:autoStop>
setting rules. This field is reset to C<0> every time the game server is
started, and set to C<-1> when it is stopped. Initial value: C<-1>

=item * C<autoUpdate> : latest triggering of check for SPADS auto-updates (see
L<autoUpdateRelease|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:autoUpdateRelease>
and L<autoUpdateDelay|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:autoUpdateDelay>
settings). Initial value: C<0>

=item * C<balance> : latest time lobby commands have been sent to balance teams
automatically, either through automatic balance management (see
L<autoBalance|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#set:autoBalance>
setting) or triggered manually (see L<balance|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#command:balance>
command). Initial value: C<0>

=item * C<battleChange> : latest battle configuration change time (eg. player
joined, player switched from spectator to player, SPADS configuration changed,
battle lobby locked...). Initial value: C<0>

=item * C<connectAttempt> : latest time a connection to lobby server was
attempted. This field is reset to C<0> when following lobby redirection.
Initial value: C<0>

=item * C<dataDump> : latest time SPADS dumped its internal dynamic data (i.e.
user preferences, user data, map hashes) to disk. Initial value: SPADS startup
timestamp

=item * C<fixColors> : latest time lobby commands have been sent to fix team
colors automatically, either through automatic battle management (see
L<autoFixColors|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#set:autoFixColors>
setting) or triggered manually (see L<fixColors|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#command:fixColors>
command). Initial value: C<0>

=item * C<floodPurge> : latest time anti-flood counters have been pruned (see
L<msgFloodAutoKick|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:msgFloodAutoKick>,
L<statusFloodAutoKick|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:statusFloodAutoKick>
and L<kickFloodAutoBan|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:kickFloodAutoBan>).
Initial value: SPADS startup timestamp

=item * C<gameOver> : time at which latest game has been considered as over.
This field is reset to C<0> every time the game server is started. Initial
value: C<0>

=item * C<lastGameEnd> : latest time the game server has been stopped. Initial
value: C<0>

=item * C<lastGameStart> : latest time the game server has been started. Initial
value: C<0>

=item * C<lastGameStartPlaying> : latest time a game started. This field is
reset to C<0> every time the game server is launched. Initial value: C<0>

=item * C<mapLearned> : latest time a map hash has been automatically learned
(see L<autoLearnMaps|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:autoLearnMaps>
setting). This fiels is reset to C<0> every time a new map list is applied.
Initial value: C<0>

=item * C<ping> : latest time a C<PING> command has been sent to lobby server.
Initial value: C<0>

=item * C<prefCachePurge> : latest time the user preferences cache has been
purged. Initial value: SPADS startup timestamp

=item * C<promote> : latest time the L<promote|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#command:promote>
command was executed successfully. Initial value: C<0>

=item * C<rotationEmpty> : latest time an event occurred that should postpone
the next automatic rotation while battle lobby is empty (see
L<rotationEmpty|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#set:rotationEmpty> setting).
Such events are: SPADS opening the battle lobby, a player leaving the battle
lobby, SPADS restoring its default preset automatically, and SPADS actually
performing the automatic rotation while empty. Initial value: SPADS startup
timestamp

=item * C<usLockRequestForGameStart> : if a request for the unitsync archives
lock is pending then this field holds the time at which the request was
performed, else it is C<0>. Initial value: C<0>

=back

=item C<getUserPref($userName,$prefName)>

This accessor returns the current value of a user's preference.

=back

=head2 Plugin management

=over 2

=item C<getPlugin($pluginName=caller())>

This function returns the plugin object matching the plugin name given as
parameter C<$pluginName>. If no parameter is provided, the plugin name of the
plugin calling the function is used.


=item C<getPluginConf($pluginName=caller())>

This function returns the plugin configuration for the plugin named
C<$pluginName>. If no parameter is provided, the plugin name of the plugin
calling the function is used. The return value is a reference to a hash using
plugin settings names as keys and plugin settings values as values.

=back

=head2 Handlers management

=over 2

=item C<addLobbyCommandHandler(\%handlers,$priority=caller(),$isPreCallback)>

This function allows plugins to set up their own handlers for Spring lobby
commands received by SPADS from lobby server. If handlers already exist for the
same command with the same priority, they are replaced.

C<\%handlers> is a reference to a hash which contains the handlers to be added:
each entry associates a lobby command (in uppercase) to a handler function
implemented by the plugin. For example, with C<< { JOINBATTLEREQUEST =>
\&hLobbyJoinBattleRequest } >>, the plugin has to implement the function
C<hLobbyJoinBattleRequest>. The parameters passed to the handlers are the
command tokens: the command name followed by command parameters. Refer to
L<Spring lobby protocol specifications|http://springrts.com/dl/LobbyProtocol/ProtocolDescription.html>
for more information.

C<$priority> is the priority of the handlers. Lowest priority number actually
means higher priority. If not provided, the plugin name is used as priority,
which means it is executed after handlers having priority C<< < 1000 >>, and
before handlers having priority C<< > 1000 >>. Usually you don't need to provide
priority, unless you use data managed by other handlers.

C<$isPreCallback> specifies whether the command handlers must be called before
or after the internal handlers of the lobby interface module. If this parameter
is set to a true value, the command handlers will be called before the lobby
interface module handlers. If this parameter is not provided or set to a false
value, the command handlers will be called after the lobby interface module
handlers.

Note: As all lobby command handlers are automatically removed by SPADS when it
is disconnected from the lobby server (due to network problems for example),
plugins should always re-set up their lobby command handlers each time SPADS
successfully reconnects. This can be done automatically by doing the
C<addLobbyCommandHandler> call in the L</onLobbySynchronized> event-based
callback (for plugins that don't need to process the commands sent by the lobby
server during the initial lobby state synchronization phase) or in the
L</onLobbyLoggedIn> event-based callback (for plugins that need to process the
commands sent by the lobby server during the initial lobby state synchronization
phase).

=item C<addSpadsCommandHandler(\%handlers,$replace=0)>

This function allows plugins to add or replace SPADS command handlers.

C<\%handlers> is a reference to a hash which contains the handlers to be added
or replaced: each entry associates a SPADS command to a handler function
implemented by the plugin. For example, with
C<< { myCommand => \&hSpadsMyCommand } >>, the plugin has to implement the
function C<hSpadsMyCommand>. The parameters passed to the handlers are:
C<$source>,C<$userName>,C<\@params>,C<$checkOnly>.

C<$source> indicates the way the command has been called (C<"pv">: private lobby
message, C<"battle">: battle lobby message, C<"chan">: master lobby channel
message, C<"game">: in game message)

C<$userName> is the name of the user issuing the command

C<\@params> is a reference to an array containing the command parameters

C<$checkOnly> indicates that the command must not be executed but only checked
for consistency (this mode is used for !callVote command)

If the command cannot be executed (invalid syntax ...) the handler must return
C<0>. If the command is correct but requires automatic parameter adjustments
(automatic case correction or name completion for example), a reference to an
array containing the adjusted command must be returned. If it can be executed
directly without any adjustment, C<1> must be returned.

C<$replace> indicates if the handlers provided can replace existing ones: C<0>
means add handlers only if there is no handler for the given command (default),
C<1> means add or replace if existing.

=item C<addSpringCommandHandler(\%handlers,$priority=caller())>

This function allows plugins to set up their own handlers for Spring AutoHost
commands received by SPADS from Spring server. If handlers already exist for the
same command with the same priority, they are replaced.

C<\%handlers> is a reference to a hash which contains the handlers to be added:
each entry associates a Spring AutoHost command to a handler function
implemented by the plugin. The Spring AutoHost command names must match the
entries declared in the C<EVENT> enum in L<engine source
code|https://github.com/beyond-all-reason/RecoilEngine/blob/master/rts/Net/AutohostInterface.cpp#L36>.
For example, with C<< { SERVER_STARTED => \&hSpringServerStarted } >>, the
plugin has to implement the function C<hSpringServerStarted>. This function will
be called every time the C<SERVER_STARTED> command is received by SPADS on the
AutoHost interface. The first parameter passed to the handler is always the
command name. The other parameters are the ones coming from the engine, as
documented in L<engine source code|https://raw.github.com/beyond-all-reason/RecoilEngine/master/rts/Net/AutohostInterface.cpp>
except that the C<msgsize> parameter is processed internally by SPADS and
removed from the parameters passed to the plugins.

C<$priority> is the priority of the handlers. Lowest priority number actually
means higher priority. If not provided, the plugin name is used as priority,
which means it is executed after handlers having priority C<< < 1000 >>, and
before handlers having priority C<< > 1000 >>. Usually you don't need to provide
priority, unless you use data managed by other handlers.

Note 1: C<GAME_LUAMSG> commands (i.e. Lua messages) often require specific
additional parsing. That's why a set of higher-level functions is dedicated to
these messages, which notably provides automatic handling of the frequently used
serialization formats (refer to the L</Lua messages management> section for more
details). It is recommended to use these functions when dealing with Lua
messages rather than the lower-level C<addSpringCommandHandler> function.

Note 2: C<PLAYER_CHAT> commands (i.e. in-game chat messages) include a numeric
C<destination> parameter. This parameter is either a player number for a private
message, or a special value indicating the type of recipients in other cases.
The corresponding constants are provided by the C<SpringAutoHostInterface>
module to ease the handling of this parameter, as listed below.

=over 4

=item * C<MSG_DEST_ALLIES = 252> (message is for allies only)

=item * C<MSG_DEST_SPECTATORS = 253> (message is for spectators only)

=item * C<MSG_DEST_EVERYONE = 254> (message is for everyone)

=item * C<MSG_DEST_SERVER = 255> (message is for server only)

To use these constants, plugins must import the C<:msgDest> export tag from the
C<SpringAutoHostInterface> module, as shown in the usage example below.

=back

  use SpringAutoHostInterface ':msgDest';

  [...]

  sub new {

    [...]

    addSpringCommandHandler({PLAYER_CHAT => \&hSpringPlayerChat});

    [...]

  }

  sub onUnload {
    removeSpringCommandHandler(['PLAYER_CHAT']);
  }

  sub hSpringPlayerChat {
    my ($command,$playerNb,$dest,$msg)=@_;
    if($dest == MSG_DEST_EVERYONE) {
      my $playerName=getSpringInterface()->getPlayerName($playerNb);
      slog("$playerName sent this message to everyone: $msg",L_NOTICE);
    }
  }

=for highlighter python

  class MyPlugin:

      def __init__(self,context):
          spads.import_constants('SpringAutoHostInterface',':msgDest')
          spads.addSpringCommandHandler({'PLAYER_CHAT': hSpringPlayerChat})

      def onUnload(self,context):
          spads.removeSpringCommandHandler(['PLAYER_CHAT']);

  [...]
  
  def hSpringPlayerChat(command, playerNb, dest, msg):
      if dest == MSG_DEST_EVERYONE:
          playerName = spads.getSpringInterface().getPlayerName(playerNb)
          spads.slog(f'{playerName} sent this message to everyone: {msg}',L_NOTICE)

=for highlighter

=item C<removeLobbyCommandHandler(\@commands,$priority=caller(),$isPreCallback)>

This function must be called by plugins which added lobby command handlers
previously using L</addLobbyCommandHandler> function, when these handlers are no
longer required (for example in the L</onUnload> callback, when the plugin is
unloaded).

C<\@commands> is a reference to an array containing the lobby command names (in
uppercase) for which the handlers must be removed.

C<$priority> is the priority of the handlers to remove. It must be the same as
the priority used when adding the handlers. If not provided, the plugin name is
used as priority. Usually you don't need to provide priority, unless you use
data managed by other handlers.

C<$isPreCallback> specifies the type of command handlers to remove (must match
the value used for the L</addLobbyCommandHandler> function call for these
handlers)

=item C<removeSpadsCommandHandler(\@commands)>

This function must be called by plugins which added SPADS command handlers
previously using L</addSpadsCommandHandler> function, when these handlers are no
longer required (for example in the L</onUnload> callback, when the plugin is
unloaded).

C<\@commands> is a reference to an array containing the SPADS command names (in
uppercase) for which the handlers must be removed.

=item C<removeSpringCommandHandler(\@commands,$priority=caller())>

This function must be called by plugins which added Spring AutoHost command
handlers previously using L</addSpringCommandHandler> function, when these
handlers are no longer required (for example in the L</onUnload> callback, when
the plugin is unloaded).

C<\@commands> is a reference to an array containing the Spring AutoHost command
names for which the handlers must be removed.

C<$priority> is the priority of the handlers to remove. It must be the same as
the priority used when adding the handlers. If not provided, the plugin name is
used as priority. Usually you don't need to provide priority, unless you use
data managed by other handlers.

=back

=head2 Lua messages management

Lua messages are just one of the various types of commands that can be received
from the engine via the autohost interface. As such, they can very well be
handled using the L</addSpringCommandHandler> function with the C<GAME_LUAMSG>
command type. However, Lua messages differ from the other types of message
coming from the engine in that they are actually generated by the game code. So
there are a lot of different "subtypes", which depend on the game being used
(and even its version). And each one of these types of Lua message has its own
specific format / serialization form. Using the L</addSpringCommandHandler>
function to implement a generic Lua message handler isn't convenient because it
leaves a lot of work to do in the plugin code just to identify the type of Lua
message and extract the useful data from the specific serialized form. Also,
doing so means each plugin will have to implement its own Lua message parsing
code just to identify those it is interested in.

Unfortunately, it is not practicable to perform the parsing and deserialization
of all these Lua messages automatically in SPADS neither, due to the high
variability of their format (both in time and depending on the game used). The
solution adopted for the plugin API involves implementing only the core
functionalities required to identify and deserialize Lua messages, while leaving
it to the plugins to specify which of these functionalities must be used to
preprocess each Lua message. Plugins are then left only to perform the final and
very specific parsing of the Lua message, if any. Thus, the plugin API offers
two main features for Lua messages management: registering/specifying Lua
messages using the L</registerLuaMsg> function (to let SPADS know how to
recognize them from their prefix and deserialize them), and declaring handlers
on these high-level messages using the L</addLuaMsgHandler> function (to let
SPADS know which functions must be called when such Lua messages are received
from the engine).

In addition to factorizing all the generic code for Lua message handling
(message recognition via prefix identification, extraction of the Lua
"validation string", deserialization of common formats, etc.), this approach
offers the significant benefit of enforcing a clear separation between the
lower-level code responsible for parsing Lua messages, and the higher-level code
that actually uses the information they convey. Except for some Lua messages
that serve a unique and highly specific purpose, it is even often preferable to
split these tasks between two separate plugins to facilitate code reuse through
plugin dependencies (i.e. one plugin is handling the parsing while others
benefit from it). A good practice is for example to implement the parsing of all
the Lua messages of a given game in one plugin dedicated to this task, and let
the other plugins just use these messages without having to worry about their
exact format.

The functions dedicated to Lua messages management are detailed hereafter:

=over 2

=item C<registerLuaMsg($msgName, $msgScript, $msgPrefix [,$valStrLength] [,$paramPreproc] [,\&parsingFunction] [,$expectedFrequency])>

This function allows plugins to declare a new Lua message, specifying how it can
be identified through a specific prefix and how its parameters must be parsed.
A Lua message can only be registered once (this function should not be confused
with the L</addLuaMsgHandler> function, which is the one to use to associate a
handler with a Lua message). Registering new Lua messages does not impact
performance, as these messages are only parsed by SPADS when a handler is
associated with them. This function returns C<1> on success and C<0> on failure.

C<$msgName> is an arbitrary name given to the Lua message, that will be used by
all the other Lua message management functions.

C<$msgScript> is the Lua script number (aka handle) used by the message, usually
either C<100> (Lua rules) or C<2000> (Lua UI). The following corresponding
constants are exported by the C<SpringAutoHostInterface> module through the
C<:luaScript> export tag (see a little further down for a complete usage example
showing how to import and use these constants):

=over 4

=item * C<LUA_SCRIPT_RULES = 100>

=item * C<LUA_SCRIPT_GAIA = 300>

=item * C<LUA_SCRIPT_UI = 2000>

=back

C<$msgPrefix> is the prefix string used to identify the message (this string is
searched at the beginning of each Lua message to determine the message type).

C<$valStrLength> is the length of the Lua "validation string". Some Lua messages
include a "validation string" consisting of a few characters, randomly generated
at the start of each game, that are added to their prefix (usually after the
prefix, but sometimes before). The C<$valStrLength> parameter informs SPADS of
their presence, length, and location: C<0> means there is no validation string.
A positive value indicates the number of characters added after the prefix. A
negative value indicates the number of characters inserted before the prefix.
A reference to an array indicates an optional validation string located after
the prefix, whose length is the first element of the array. This parameter is
optional (default value: C<0>).

C<$paramPreproc> is the preprocessing mode for the parameters. SPADS provides
automatic management of some serialization formats commonly used by Lua
messages. These preprocessing modes can be enabled by providing the
corresponding constants as C<$paramPreproc> value (the base64, zlib, and JSON
preprocessing modes can be combined by performing a bitwise OR operation on the
constants). Here are the preprocessing modes available and the corresponding
constants that can be imported from the C<SpringAutoHostInterface> module with
the C<:luaPreproc> export tag (see a little further down for a complete usage
example showing how to import and use these constants):

=over 4

=item * C<LUA_PREPROC_NONE = 0> (no parameter preprocessing: parameters are
passed as is to the custom parsing function if defined, or directly to the
handlers otherwise)

=item * C<LUA_PREPROC_NOPARAM = 1> (no parameter expected: a check is performed
to ensure that the Lua message contains no parameter)

=item * C<LUA_PREPROC_BASE64 = 2> (the parameter must be decoded using
Base64URL)

=item * C<LUA_PREPROC_ZLIB = 4> (the parameter must be uncompressed using zlib)

=item * C<LUA_PREPROC_JSON = 8> (the parameter must be parsed as JSON data)

This parameter is optional (default value: C<LUA_PREPROC_NONE>)

=back

C<\&parsingFunction> is a reference to the custom parsing function in charge of
performing any remaining specific tasks on the message parameter before passing
it to the handlers. This function receives the Lua parameter as first parameter
(either raw binary data if C<$paramPreproc> is set to C<LUA_PREPROC_NONE>, or
data preprocessed according to the selected mode(s) otherwise), and the Lua
message prefix as second parameter. Upon success, the function must return the
parsed/deserialized parameter, which will be passed to the message handlers.
Upon failure, the function must return C<undef> (or C<None> for Python plugins)
as first value, and the error message (typically a decoding or parsing error) as
second value. The C<\&parsingFunction> parameter is optional. If omitted, it
implies that no additional processing is required on the message parameter and
that it will be passed to the handlers as is.

C<$expectedFrequency> is the expected frequency of the Lua message, defined as
the estimated number (integer) of messages of this type received by the engine
per client per minute. This value doesn't need to be accurate, as SPADS uses
this parameter solely to optimize the order in which prefixes are tested when
identifying a Lua message: the prefixes of the most frequent messages are tested
first. This parameter can also be used to force the prioritization of longer
prefixes in case of ambiguity (i.e. when some prefixes are contained within
others), in order to resolve conflicts. This parameter is optional (default
value: C<0>).

Here is an example that registers a Lua message as it is currently used by the
game Beyond All Reason to broadcast the activity of a client every 2 seconds.
The message has a validation string of 2 characters and no parameter:

    registerLuaMsg(
      'ActivityBroadcast',  # Arbitrary name given to the Lua message
      LUA_SCRIPT_RULES,     # Lua script number (aka handle) used by the message
      '^',                  # Prefix string used to identify the message
      2,                    # Length of the Lua "validation string"
      LUA_PREPROC_NOPARAM,  # Lua parameter preprocessing mode
      undef,                # Callback for custom Lua parameter parsing
      30,                   # Expected frequency of the Lua message
    );

=for highlighter python

      spads.registerLuaMsg(
        'ActivityBroadcast', # Arbitrary name given to the Lua message
        LUA_SCRIPT_RULES,    # Lua script number (aka handle) used by the message
        '^',                 # Prefix string used to identify the message
        2,                   # Length of the Lua "validation string"
        LUA_PREPROC_NOPARAM, # Lua parameter preprocessing mode
        None,                # Callback for custom Lua parameter parsing
        30,                  # Expected frequency of the Lua message
      )

=for highlighter

Here is another example, that registers a Lua message as it is currently used by
the game Beyond All Reason to send the unit definitions at start of the game.
The message uses a compressed JSON structure as parameter and no validation
string:

    registerLuaMsg(
      'UnitDefs',                           # Arbitrary name given to the Lua message
      LUA_SCRIPT_RULES,                     # Lua script number (aka handle) used by the message
      'unitdefs:',                          # Prefix string used to identify the message
      0,                                    # Length of the Lua "validation string"
      LUA_PREPROC_ZLIB | LUA_PREPROC_JSON,  # Lua parameter preprocessing mode
    );

=for highlighter python

    spads.registerLuaMsg(
      'UnitDefs',                           # Arbitrary name given to the Lua message
      LUA_SCRIPT_RULES,                     # Lua script number (aka handle) used by the message
      'unitdefs:',                          # Prefix string used to identify the message
      0,                                    # Length of the Lua "validation string"
      LUA_PREPROC_ZLIB | LUA_PREPROC_JSON,  # Lua parameter preprocessing mode
    )

=for highlighter

Finally, here is a a complete usage example, including the imports of the required
constants from the C<SpringAutoHostInterface> module and the automatic
unregistration of the message when the plugin is unloaded. This example
registers a Lua message as it is current used by the game Beyond All Reason to
transmit game events to SPADS for custom processing. The message does not
include a validation string but contains a parameter with the custom syntax
C<< <playerName> <event> <gameTime> >>, encoded in Base64URL:

  use SpringAutoHostInterface (':luaScript',':luaPreproc');

  sub new {

    [...]

    my $regResult = registerLuaMsg(
      'LuaSpads',           # Arbitrary name given to the Lua message
      LUA_SCRIPT_RULES,     # Lua script number (aka handle) used by the message
      'lu@$p@d$:',          # Prefix string used to identify the message
      0,                    # Length of the Lua "validation string"
      LUA_PREPROC_BASE64,   # Lua parameter preprocessing mode
      \&luaSpadsParser,     # Callback for custom Lua parameter parsing
      0,                    # Expected frequency of the Lua message
    );

    if(! $regResult) {
      slog("Failed to register Lua message",L_ERROR);
      return undef;
    }

    [...]

  }

  sub onUnload {
    unregisterLuaMsg('LuaSpads',1);
  }

  sub luaSpadsParser {
    my ($luaMsgParam,$luaMsgPrefix)=@_;
    return (undef,'invalid data')
        unless($luaMsgParam =~ /^<([^>]+)> <(.+)> <(\d+)>$/);
    return {
      playerName => $1,
      event => $2,
      gameTime => $3,
    };
  }

=for highlighter python

  import re

  class MyPlugin:

      def __init__(self,context):

          [...]

          spads.import_constants('SpringAutoHostInterface',':luaScript',':luaPreproc')

          regResult = spads.registerLuaMsg(
              'LuaSpads',           # Arbitrary name given to the Lua message
              LUA_SCRIPT_RULES,     # Lua script number (aka handle) used by the message
              'lu@$p@d$:',          # Prefix string used to identify the message
              0,                    # Length of the Lua "validation string"
              LUA_PREPROC_BASE64,   # Lua parameter preprocessing mode
              luaSpadsParser,       # Callback for custom Lua parameter parsing
              0,                    # Expected frequency of the Lua message
          )

          if not regResult:
              spads.slog("Failed to register Lua message",L_ERROR)
              raise Exception("Plugin initialization failure")

      def onUnload(self,reason):
          spads.unregisterLuaMsg('LuaSpads',True)

  def luaSpadsParser(luaMsgParam,luaMsgPrefix):
      params = re.search('^<([^>]+)> <(.+)> <(\\d+)>$',luaMsgParam)
      if not params:
          return (None, 'invalid data')
      return {
          'playerName': params.group(1),
          'event': params.group(2),
          'gameTime': params.group(3),
      }

=for highlighter

=item C<unregisterLuaMsg($msgName [,$force])>

This function must be called by plugins that have previously registered Lua
messages using the L</registerLuaMsg> function, when those messages are no
longer useful (for example, in the L</onUnload> callback when the plugin is
being unloaded). It returns C<0> on failure, and C<1> + the number of
auto-removed handlers on success.

C<$msgName> is the name of the Lua message to unregister (as provided when it
was registered with the L</registerLuaMsg> function).

C<$force> is a boolean indicating whether the Lua message must be unregistered
even if it still has associated handlers (in this case the associated handlers
are automatically removed). This parameter is optional. The default value is
C<false>, which prevents unregistering Lua messages that still have associated
handlers.

=item C<addLuaMsgHandler($msgName, \&handlerFunction [,$priority])>

This function allows plugins to associate handlers with Lua messages that have
been registered beforehand using the L</registerLuaMsg> function (not
necessarily by the same plugin). It returns C<1> on success and C<0> on failure.

C<$msgName> is the name of the Lua message to which a handler must be
associated. It must match the name provided when the message was registered with
the L</registerLuaMsg> function.

C<\&handlerFunction> is a reference to a function that will be called every time
the Lua message is received by SPADS on the autohost interface. Here are the
parameters passed to this function:

=over 4

=item * C<$playerNb>: internal player number used by the game server to identify
the player who sent the Lua message (this number can be resolved to the player
name by using the C<getPlayerName> method of the C<SpringAutoHostInterface>
object, as detailed in the L</getSpringInterface> accessor documentation)

=item * C<$luaScript>: Lua script number (aka handle) used by the message (refer
to the C<$msgScript> parameter of the L</registerLuaMsg> function for more
details)

=item * C<$luaMode>: Lua mode number used by the message. There are three
different modes: C<0> (default), C<'a'> (allies), and C<'s'> (spectators). The
following corresponding constants are exported by the C<SpringAutoHostInterface>
module through the C<:luaMode> export tag:

=over 6

=item * C<LUA_MODE_ALL = 0>

=item * C<LUA_MODE_ALLIES = 'a'>

=item * C<LUA_MODE_SPECTATORS = 's'>

Plugins can import these constants like this for example:

  use SpringAutoHostInterface ':luaMode';

=for highlighter python

  class MyPlugin:
      def __init__(self,context):
          spads.import_constants('SpringAutoHostInterface',':luaMode')

=for highlighter

=back

=item * C<$msgName>: name of the Lua message (as provided when it was registered
with the L</registerLuaMsg> function)

=item * C<$msgParam>: parameter of the message (preprocessed according to the
C<$paramPreproc> and C<\&parsingFunction> parameters of the L</registerLuaMsg>
function)

=item * C<$validationStr>: validation string of the message (refer to the
C<$valStrLength> parameter of the L</registerLuaMsg> function for more details)

=back

C<$priority> is the priority of the handler. A lower numerical value actually
indicates a higher priority. This parameter is optional. If it is not provided,
the plugin name is used as the priority, which behaves as a priority of C<1000>
regarding execution order. Usually it is not necessary to specify a priority,
except when a handler requires data coming from another handler for instance.

Here is a a complete usage example, including the automatic removal of the
handler when the plugin is unloaded:

  sub new {

    [...]

    my $addHdlResult = addLuaMsgHandler('MapMark',\&hLuaMapMark);
    if(! $addHdlResult) {
      slog("Failed to add Lua message handler",L_ERROR);
      return undef;
    }

    [...]

  }

  sub onUnload {
    removeLuaMsgHandler('MapMark');
  }

  sub hLuaMapMark {
    my ($playerNb,$luaScript,$luaMode,$msgName,$r_msgParam,$validationStr)=@_;
    my $playerName=$r_msgParam->{playerName};
    my $text=$r_msgParam->{text};
    slog("Player $playerName added a mark with text: $text",L_NOTICE);
  }

=for highlighter python

  class MyPlugin:

      def __init__(self,context):

          [...]

          addHdlResult = spads.addLuaMsgHandler('MapMark',hLuaMapMark)
          if not addHdlResult:
              spads.slog("Failed to add Lua message handler",L_ERROR)
              raise Exception("Plugin initialization failure")

      def onUnload(self,reason):
          spads.removeLuaMsgHandler('MapMark')

  def hLuaMapMark(playerNb,luaScript,luaMode,msgName,msgParam,validationStr):
      playerName=msgParam['playerName']
      text=msgParam['text']
      spads.slog("Player %s added a mark with text: %s" % (playerName,text),L_NOTICE)

=for highlighter

=item C<removeLuaMsgHandler($msgName [,$priority])>

This function must be called by plugins that have previously added Lua message
handlers using the L</addLuaMsgHandler> function, when those handlers are no
longer useful (for example, in the L</onUnload> callback when the plugin is
being unloaded). It returns C<1> on success and C<0> on failure.

C<$msgName> is the name of the Lua message to which the handler to remove is
associated.

C<$priority> is the priority of the handler to remove. It must match the
priority that was used when adding the handler. This parameter is optional.
If it is not provided, the plugin name is used as the priority.

=back

=head2 SPADS operations

=over 2

=item C<applyBattlePreset($battlePresetName)>

This function loads a battle preset from SPADS configuration and applies it to
the hosted lobby.

=item C<applyHostingPreset($hostingPresetName)>

This function loads a hosting preset from SPADS configuration and applies it to
the hosted lobby.

=item C<applyPreset($presetName,$r_settingsOverrides=undef,$bPresetOverride=undef)>

This function loads a global preset from SPADS configuration and applies it to
the hosted lobby, with optional overrides.

C<$presetName> is the name of the global preset that must be loaded

C<$r_settingsOverrides> is a reference to a hash containing the overrides to
apply to the global preset just after it is loaded, before applying it to the
lobby. The keys are the names of the preset settings that must be overridden and
the values are the new values to apply. This parameter is optional.

C<$bPresetOverride> is the battle preset override to apply to the global preset
just after it is loaded, before applying it to the lobby. It contains the name
of the battle preset that must be loaded (on top of the default battle preset if
any). This parameter is optional.

=item C<cancelCloseBattle()>

=item C<cancelQuit($reason)>

=item C<closeBattle($reason,$silentMode=0)>

This function makes SPADS close current battle lobby.

The C<$reason> parameter must be a string containing the reason for closing the
battle lobby.

The C<$silentMode> parameter is an optional boolean parameter specifying if the
broadcast message (which is normally sent when the battle lobby is closed) must
be prevented.

=item C<getUserAccessLevel($user)>

=item C<isSettingValueAllowed($type,$name,$value)>

This function checks if a value is allowed for a specific setting. It returns
C<1> if the value is allowed, or C<0> else.

C<$type> is the type of the setting for which a value must checked (C<"set"> for
preset setting, C<"hSet"> for hosting setting, or C<"bSet"> for battle setting)

C<$name> is the name of the setting for which a value must checked

C<$value> is the value that must be checked

=item C<loadArchives(\&callback,$printModUpdateMsg,$mode)>

This function triggers a (re)load of the map and mod/game content archive files.
This operation can be performed asynchronously (if the C<\&callback> parameter
is provided), or synchronously (if the C<\&callback> parameter is not defined).
It should never be launched in synchronous mode from main SPADS process.

C<\&callback> is the callback function that will be called once the archives
loading operation is complete (in asynchronous mode). This callback function
receives as unique parameter the number of archive files loaded (C<0> upon
failure). The C<\&callback> parameter is optional. If it is not provided, the
operation is performed in synchronous mode. In this case it is the
C<loadArchives> function itself that returns the number of archive files loaded.

C<$printModUpdateMsg> is a boolean indicating whether a message must be sent in
lobby and game if, as a result of the operation, a new game/version is
identified as target game for current battle lobby. This parameter is optional
(default value: C<false>).

C<$mode> is the archive loading mode (number). It must be one of the following
constants, or combination of them obtained via bitwise OR operation:

=over 4

=item * C<LOADARCHIVES_DEFAULT = 0> (default loading mode: ignores archives that
are already loaded and loads only new archives)

=item * C<LOADARCHIVES_RELOAD = 1> (reload mode: does not ignore archives that
are already loaded, which is useful if an archive has been modified in the
meantime)

=item * C<LOADARCHIVES_GAME_ONLY = 2> (game only mode: ignores map archives and
loads only game archives)

=back

Perl plugins can use these constants directly by prefixing them with C<::>, like
this for example:

  sub new {

    [...]

    loadArchives(\&postLoadArchivesFunc,1,::LOADARCHIVES_RELOAD);

    [...]
  }

  sub postLoadArchivesFunc {
    my ($nbArchivesLoaded)=@_;
    slog("Number of archives loaded: $nbArchivesLoaded",L_NOTICE);
  }

Python plugins must import them using the C<:loadArchivesMode> export tag from
main SPADS namespace, like this for example:

=for highlighter python

  class MyPlugin:

      def __init__(self,context):

          [...]

          spads.import_constants('main',':loadArchivesMode')
          spads.loadArchives(postLoadArchivesFunc,True,LOADARCHIVES_RELOAD)

  def postLoadArchivesFunc(nbArchivesLoaded):
      spads.slog("Number of archives loaded: %d" % nbArchivesLoaded,L_NOTICE)

=for highlighter

=item C<queueLobbyCommand(\@lobbyCommand)>

=item C<quit($type,$reason,$exitCode=0)>

=item C<rehost($reason)>

=item C<updateSetting($type,$name,$value)>

This function updates current SPADS configuration in memory by changing the
value of a setting and applying it immediatly. This function does not modify
configuration files on disk. The new value provided by the plugin is not
checked: the plugin is reponsible for providing only correct values (see
L</isSettingValueAllowed> function).

C<$type> is the type of setting to update (C<"set"> for preset setting,
C<"hSet"> for hosting setting, or C<"bSet"> for battle setting)

C<$name> is the name of the setting to update

C<$value> is the new value of the setting

=back

=head2 AutoHost messaging system

=over 2

=item C<answer($message)>

This function must only be called from a SPADS command handler. It sends a
message to the user who issued the command, using the same communication channel
that has been used to send the command to SPADS: a private message, a message in
battle lobby, a message in game or a message in a lobby chat channel.

=item C<broadcastMsg($message)>

This function sends a message simultaneously in the battle lobby (if open), in
the game (if running) and in the broadcast channels (as configured by the
L<broadcastChannels|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:broadcastChannels>
global setting).

=item C<invalidSyntax($user,$commandName,$cause='')>

This function must only be called from a SPADS command handler. It triggers
the default SPADS behavior when a user calls a command using invalid syntax, as
detailed below:

It answers to the user (using the same communication channel as the one used to
call the command) with a message indicating that the command usage is invalid.
This message includes a detailed reason if provided as C<$cause> parameter. If
the user is not in game, it also automatically sends the corresponding command
help in a private message.

C<$user> is the user who called the SPADS command

C<$commandName> is the name of the SPADS command which was called with invalid
syntax

C<$cause> is the detailed reason explaining why the command usage is invalid
(optional)

=item C<sayBattle($message)>

This functions sends a message in the battle lobby (if open).

=item C<sayBattleAndGame($message)>

This function sends a message simultaneously in the battle lobby (if open) and
in the game (if running).

=item C<sayBattleUser($user,$message)>

This function sends a message in the battle lobby (if open) to a specific user:
only this user will receive the message, but for this user the message will
appear in the battle lobby instead of being a private chat message.

=item C<sayChan($channel,$message)>

This functions sends a message in a specific lobby chat channel (if already
joined by SPADS).

=item C<sayGame($message)>

This functions sends a message in the game (if running).

=item C<sayPrivate($user,$message)>

This function sends a private message to a user.

=back

=head2 Time utils

=over 2

=item C<getDirModifTime($directory)>

=item C<secToDayAge($seconds)>

=item C<secToTime($seconds)>

=back

=head2 Data formatting

=over 2

=item C<formatArray>

=item C<formatFloat($float)>

=item C<formatInteger($integer)>

=item C<formatList>

=back

=head2 Forking processes

=over 2

=item C<createDetachedProcess($applicationPath,\@commandParams,$workingDirectory,$createNewConsole)>

This function allows plugins to create a new detached/daemon process, which can
keep running even if the main SPADS process exits. It returns C<1> if the new
process has correctly been created, C<0> else.

C<$applicationPath> is the absolute path of the application that will be
executed in the detached process.

C<\@commandParams> is a reference to an array containing the parameters passed
to the application.

C<$workingDirectory> is the working directory for the detached process.

C<$createNewConsole> indicates if a console must be created for the detached
process: C<0> means no console is created for the process (daemon mode) C<1>
means a new console will be created for the detached process (this mode is only
available on Windows system)

=item C<forkProcess(\&processFunction,\&endProcessCallback,$preventQueuing=1)>

This function allows plugins to fork a process from main SPADS process, for
parallel processing. In scalar context it returns the PID of the forked process
on success, C<-1> if the fork request has been queued, or C<0> if the fork
request failed. In list context it returns the PID as first parameter and a
handle as second parameter. This handle can be passed as parameter to the
L</removeProcessCallback> function to remove the C<endProcessCallback> callback.

Note: this function cannot be used by Python plugins on Windows system (refer to
section L<"PYTHON SPECIFIC NOTES - Windows limitations"|/Windows limitations>
for details).

C<\&processFunction> is a reference to a function containing the code to be
executed in the forked process (no parameter is passed to this function). This
function can call C<exit> to end the forked process with a specific exit code.
If it returns without calling exit, then the exit code C<0> will be used.

C<\&endProcessCallback> is a reference to a function containing the code to be
executed in main SPADS process, once the forked process exited. Following
parameters are passed to this function: C<$exitCode> (exit code of the forked
process), C<$signalNb> (signal number responsible for forked process termination
if any), C<$hasCoreDump> (boolean flag indicating if a core dump occurred in the
forked process), C<$pid> (PID of the forked process that just exited).

C<$preventQueuing> is an optional boolean parameter (default value: C<1>)
indicating if the fork request must not be queued (i.e., the fork request will
fail instead of being queued if too many forked processes are already running)

=item C<forkCall(\&processFunction,\&endProcessCallback,$preventQueuing=0)>

This function allows plugins to call a function asynchronously and retrieve the
data returned by this function (this is done internally by forking a process to
execute the function and use a socketpair to transmit the result back to the
parent process). In scalar context it returns the PID of the forked process on
success, C<-1> if the fork request has been queued, or C<0> on error. In list
context it returns the PID as first parameter and a handle as second parameter.
This handle can be passed as parameter to the L</removeProcessCallback> function
to remove the C<endProcessCallback> callback.

Note: this function cannot be used by Python plugins on Windows system (refer to
section L<"PYTHON SPECIFIC NOTES - Windows limitations"|/Windows limitations>
for details).

C<\&processFunction> is a reference to a function containing the code to be
executed in the forked process (no parameter is passed to this function). This
function must not call C<exit>, it should use C<return> instead to return
values (scalars, arrays, hashes...) that will be passed to the callback.

C<\&endProcessCallback> is a reference to a function containing the code to be
executed in main SPADS process, once the forked function call
(C<\&processFunction>) returned. The values returned by the forked function call
will be passed as parameters to this callback.

C<$preventQueuing> is an optional boolean parameter (default value: C<0>)
indicating if the fork request must not be queued (i.e., the fork request will
fail instead of being queued if too many forked processes are already running)

=item C<removeProcessCallback($processHandle)>

This function can be used by plugins to remove the callbacks on forked processes
added beforehand with the L</forkProcess> and L</forkCall> functions, if the 
callback hasn't been called yet (i.e. the corresponding forked process didn't
exit yet). It returns C<1> if the callback could be removed, C<0> else.

C<$processHandle> is an internal process handle, returned as second return value
by the L</forkProcess> and L</forkCall> functions.

=back

=head2 Timers management

=over 2

=item C<addTimer($name,$delay,$interval,\&callback)>

This function allows plugins to add timed events (timers) in order to delay
and/or repeat code execution. It returns C<1> if the timer has correctly been
added, C<0> else.

C<$name> is a unique name given by the plugin for this timer.

C<$delay> is the delay in seconds before executing the C<\&callback> function.

C<$interval> is the interval in seconds between each execution of the
C<\&callback> function. If this value is set to C<0>, the C<\&callback> function
will be executed only once.

C<\&callback> is a reference to a function containing the code to be executed
when the timed event occurs. This callback must not be blocking, otherwise SPADS
may become unstable.

=item C<removeTimer($name)>

This function must be used by plugins to remove timed events (timers) added
previously with the L</addTimer> function. It returns C<1> if the timer could be
removed, C<0> else. Note: Non-repeating timers (i.e. having null interval value)
are automatically removed once they are triggered. 

C<$name> is the unique timer name given by the plugin when the timer was added
using the L</addTimer> function.

=back

=head2 Sockets management

=over 2

=item C<addSocket(\$socketObject,\&readCallback)>

This function allows plugins to add sockets to SPADS asynchronous network
system. It returns C<1> if the socket has correctly been added, C<0> else.

Note: this function cannot be used by Python plugins on Windows system (refer to
section L<"PYTHON SPECIFIC NOTES - Windows limitations"|/Windows limitations>
for details).

C<\$socketObject> is a reference to a socket object created by the plugin

C<\&readCallback> is a reference to a plugin function containing the code to
read the data received on the socket. This function will be called automatically
every time data are received on the socket, with the socket object as unique
parameter. It must not block, and only unbuffered functions must be used to read
data from the socket (C<sysread()> or C<recv()> for example).

=item C<removeSocket(\$socketObject)>

This function allows plugins to remove sockets from SPADS asynchronous network
system. It returns C<1> if the socket has correctly been removed, C<0> else.

C<\$socketObject> is a reference to a socket object previously added by the
plugin

=back

=head2 Python specific

=over 2

=item C<fix_string(spads_string[,...])>

This function allows Python plugins to automatically convert byte strings to
normal strings if needed. The function takes any number of byte strings or
normal strings as parameters, and returns them converted to normal strings if
needed (parameters which are already normal strings are returned without any
modification). Refer to section L<"PYTHON SPECIFIC NOTES - Perl strings conversions"|/Perl strings conversions>
for the use case of this function. Here is an example of usage:

=for highlighter python

  class MyPlugin:

  [...]
  
      def onPrivateMsg(self,userName,message):
          (userName,message)=spads.fix_string(userName,message)

  [...]
  
  def hMyCommand(source,user,params,checkOnly):
      user=spads.fix_string(user)
      for i in range(len(params)):
          params[i]=spads.fix_string(params[i])

=for highlighter

=item C<get_flag(flag_name)>

This function allows Python plugins to retrieve indicators (boolean flags)
regarding the behavior of the plugin API and the availability of
functionalities on current system.

Currently 3 flags are supported:

=over 3

=item * C<can_add_socket> : indicates if the L</addSocket> function of the
plugin API is available from Python plugin on this system

=item * C<can_fork> : indicates if the fork functions of the plugin API
(L</forkProcess> and L</forkCall>) are available from Python plugins on this
system

=item * C<use_byte_string> : indicates if the strings passed as parameters to
Python plugin callbacks on this system are Python byte strings or normal Python
strings

=back

Here is an example of usage:

=for highlighter python

  if spads.get_flag('can_add_socket'):
      spads.addSocket(socket,readSocketCallback)
  else:
      spads.slog("This plugin requires the addSocket function",L_ERROR)
      return False

=for highlighter

=item C<import_constants(perl_module_name, constantNameOrTag [, ...])>

This function allows Python plugins to import constants from Perl modules into
their own namespace, as global variables. It is very similar to executing the
Python statement S<C<< from <module_name> import <identifier>, ... >>>, except
it imports symbols from Perl modules instead of Python modules. It only works on
global constants (not functions), and can only import symbols from Perl modules
that have already been loaded by SPADS. The return value is the number of
constants actually imported.

C<perl_module_name> is the name of the Perl module from which constants must be
imported. This parameter is optional, the default value is C<"main"> which is
the main SPADS core namespace.

C<constantNamesOrTags> consists in one or several import identifiers. These
identifiers can be either the name of a constant to import, or an export tag
declared by the Perl module. Export tags are identifiers starting with C<:> that
group together multiple symbols, which makes it possible to import them all at
once. The special C<":all"> export tag is usually defined by Perl modules as
containing all the identifiers that can be exported by the module. In order to
mimic S<C<from ... import ...>> statement behavior, C<"*"> is defined as an
alias for C<":all">. It is also the default value if no identifier to import is
provided.

Note: This function cannot be called until the plugin module has been fully
initialized by the Python interpreter. Therefore, it cannot be called from the
top-level code of the module. However, it can be called from the plugin
constructor, which is the recommended location.

Here are some examples of usage:

=for highlighter python

  class MyPlugin:

      def __init__(self,context):

          # Import the SRV_STATE_GAME_STARTED constant as a global variable
          spads.import_constants('SpringAutoHostInterface', 'SRV_STATE_GAME_STARTED')

          # Import the CLI_STATE_LEFT and CLI_STATE_KICKED constants as global variables
          spads.import_constants('SpringAutoHostInterface', 'CLI_STATE_LEFT', 'CLI_STATE_KICKED')

          # Import all the LOBBY_STATE_* constants as global variables
          spads.import_constants('main',':lobbyState')

          # Import all the constants exported by the SpringAutoHostInterface module as global variables
          spads.import_constants('SpringAutoHostInterface', ':all')

          # Exactly the same thing:
          spads.import_constants('SpringAutoHostInterface', '*')

          # Same thing again:
          spads.import_constants('SpringAutoHostInterface')

  [...]

  def myFunction():

      # All the constants imported previously can be used as global variables anywhere in the plugin code
      if spads.getLobbyState() >= LOBBY_STATE_CONNECTED:
          spads.slog("SPADS is connected to lobby server",L_NOTICE)

      springInterface = spads.getSpringInterface()

      if springInterface.getState() == SRV_STATE_GAME_STARTED:
          spads.slog("A game is in progress",L_NOTICE)

          playerData = springInterface.getPlayer('joe')
          if playerData:
              if playerData["disconnectCause"] == CLI_STATE_LEFT:
                  spads.slog("Joe has left",L_NOTICE)
              elif playerData["disconnectCause"] == CLI_STATE_KICKED:
                  spads.slog("Joe has been kicked !",L_NOTICE)
          else:
              spads.slog("Joe is not a participant of this game",L_NOTICE)

=for highlighter

=back

=head1 SHARED DATA

=head2 Constants

Following constants are directly accessible from Perl plugin modules (accessible
via C<perl.eval('$::SpadsPluginApi::...')> from Python plugin modules):

=over 2

=item * C<$spadsVersion> : SPADS version

=item * C<$spadsDir> : SPADS main directory (aka SPADS installation directory)

=back

=head2 Variables

Following variables are directly accessible from Perl plugin modules (accessible
via C<perl.eval('...')> from Python plugin modules), but it is strongly
recommended to use the accessors from the API instead:

=over 2

=item * C<$::autohost> (see L</getSpringInterface>)

=item * C<$::bosses> (see L</getBosses>)

=item * C<%::conf> (see L</getSpadsConf>)

=item * C<%::confMacros> (see L</getConfMacros>)

=item * C<%::currentVote> (see L</getCurrentVote>)

=item * C<$::lobby> (see L</getLobbyInterface>)

=item * C<$::lobbyState> (see L</getLobbyState>)

=item * C<$::p_runningBattle> (see L</getRunningBattle>)

=item * C<%::plugins> (see L</getPlugin>)

=item * C<@::pluginsOrder> (see L</getPluginList>)

=item * C<$::spads> (see L</getSpadsConfFull>)

=item * C<%::spadsCmdHandlers> (see L</addSpadsCommandHandler> and
L</removeSpadsCommandHandler>)

=item * C<$::springPid> (see L</getSpringPid>)

=item * C<$::springServerType> (see L</getSpringServerType>)

=item * C<%::timestamps> (see L</getTimestamps>)

=back

=head1 SEE ALSO

L<SPADS plugin development tutorials (Perl)|https://github.com/Yaribz/SPADS/wiki/SPADS-plugin-development>

L<SPADS plugin development tutorials (Python)|https://github.com/Yaribz/SPADS/wiki/SPADS-plugin-development-(Python)>

Commented SPADS plugin templates (Perl): L<Simple plugin|http://planetspads.free.fr/spads/plugins/templates/commented/MySimplePlugin.pm>, L<Configurable plugin|http://planetspads.free.fr/spads/plugins/templates/commented/MyConfigurablePlugin.pm>, L<New command plugin|http://planetspads.free.fr/spads/plugins/templates/commented/MyNewCommandPlugin.pm>

Commented SPADS plugin templates (Python): L<Simple plugin|http://planetspads.free.fr/spads/plugins/templates/commented/mysimpleplugin.py>, L<Configurable plugin|http://planetspads.free.fr/spads/plugins/templates/commented/myconfigurableplugin.py>, L<New command plugin|http://planetspads.free.fr/spads/plugins/templates/commented/mynewcommandPlugin.py>

L<SPADS documentation|http://planetspads.free.fr/spads/doc/spadsDoc.html>, especially regarding plugins management: L<pluginsDir setting|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:pluginsDir>, L<autoLoadPlugins setting|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#global:autoLoadPlugins>, L<plugin command|http://planetspads.free.fr/spads/doc/spadsDoc_All.html#command:plugin>

L<Spring lobby protocol specifications|http://springrts.com/dl/LobbyProtocol/ProtocolDescription.html>

L<Spring autohost protocol specifications (from source comments)|https://raw.github.com/beyond-all-reason/RecoilEngine/master/rts/Net/AutohostInterface.cpp>

L<Introduction to Perl|http://perldoc.perl.org/perlintro.html>

Inline::Python Perl module (the bridge between Perl and Python): L<documentation from meta::cpan|https://metacpan.org/pod/Inline::Python>, L<GitHub repository|https://github.com/niner/inline-python-pm>

=head1 COPYRIGHT

Copyright (C) 2013-2026  Yann Riou <yaribzh@gmail.com>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

=cut
