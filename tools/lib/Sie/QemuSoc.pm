package Sie::QemuSoc;

# Helpers shared by the QEMU table generators of gen_soc_qemu.pl.

use warnings;
use strict;
use base 'Exporter';
use Sie::Utils;

our @EXPORT = qw|writeSource socValue cString parseEndpoint getProperties getWires getRealizeOrder|;

# A generated C source: tabs become spaces and the file ends with one newline.
sub writeSource {
	my ($file, $data) = @_;
	open my $fp, ">", $file or die "open($file): $!";
	print $fp tabsToSpaces($data =~ s/\n+\z/\n/r);
	close $fp;
}

sub socValue {
	my ($cpu_meta, $key, $count) = @_;
	my $value = $cpu_meta->{soc}->{$key};
	die "Missing .$key in $cpu_meta->{name}.cfg" if !$value;
	die "Invalid .$key in $cpu_meta->{name}.cfg" if defined($count) && @$value != $count;
	return $value;
}

sub cString {
	my ($value) = @_;
	return '"'.($value // "").'"';
}

sub parseEndpoint {
	my ($cpu_meta, $endpoint, $realized) = @_;
	die "Invalid endpoint $endpoint in $cpu_meta->{name}.cfg" if $endpoint !~ /^(\w+):([\w-]+)(?:\[(\d+)\])?$/;
	my ($device, $line, $n) = ($1, $2, $3 // 0);
	die "Unknown device $device in $cpu_meta->{name}.cfg" if $device ne "CPU" && !$realized->{$device};
	return ($device, $line, $n);
}

# The QEMU properties of the modules: .property <module> <property> <value>.
sub getProperties {
	my ($cpu_meta, $realized) = @_;
	my @properties;
	for my $property (@{$cpu_meta->{soc_wiring}->{property} // []}) {
		die "Invalid .property in $cpu_meta->{name}.cfg: @$property" if @$property != 3 || !$realized->{$property->[0]};
		my ($module_name, $name, $value) = map { cString($_) } @$property;
		push @properties, ["$module_name,", "$name,", $value];
	}
	return @properties;
}

# One table row per .connect, .clock and .link of the SoC config.
# A .link points to a device or to its child, such as a bus.
sub getWires {
	my ($cpu_meta, $realized, $kind_prefix) = @_;
	my $cpu = $cpu_meta->{name};
	my @wires;
	for my $kind (qw(connect clock link)) {
		for my $wire (@{$cpu_meta->{soc_wiring}->{$kind} // []}) {
			die "Invalid .$kind in $cpu.cfg: @$wire" if @$wire != 2;
			my ($out_device, $out_line, $out_n) = parseEndpoint($cpu_meta, $wire->[0], $realized);
			my ($in_device, $in_line, $in_n);
			if ($kind eq "link" && $wire->[1] !~ /:/) {
				($in_device) = parseEndpoint($cpu_meta, "$wire->[1]:-", $realized);
				($in_line, $in_n) = ("", 0);
			} else {
				($in_device, $in_line, $in_n) = parseEndpoint($cpu_meta, $wire->[1], $realized);
			}
			push @wires, [
				$kind_prefix.uc($kind).",",
				cString($out_device).",", cString($out_line).",", "$out_n,",
				cString($in_device).",", cString($in_line).",", $in_n,
			];
		}
	}
	return @wires;
}

# A module realizes after the modules whose clocks it reads; a kernel realizes with its wrapper, right after it.
# Clock inputs named in $unordered, such as bus interface clocks that loop back to the clock source, set no order.
sub getRealizeOrder {
	my ($cpu_meta, $wrappers, $clock_source, $unordered) = @_;
	my $cpu = $cpu_meta->{name};
	my @names = grep { $cpu_meta->{modules}->{$_}->{qemu} } @{$cpu_meta->getModuleNames()};
	my $unit = sub { $wrappers->{$_[0]} // $_[0] };

	my %prerequisites;
	my $add_prerequisite = sub {
		my ($module, $prerequisite) = map { $unit->($_) } @_;
		$prerequisites{$module}->{$prerequisite} = 1 if $module ne $prerequisite;
	};
	for my $name (@names) {
		$add_prerequisite->($name, $clock_source) if $cpu_meta->{modules}->{$name}->{clock};
	}
	for my $wire (@{$cpu_meta->{soc_wiring}->{clock} // []}) {
		my ($out_device) = split(/:/, $wire->[0]);
		my ($in_device, $in_line) = split(/:/, $wire->[1]);
		next if $out_device eq "CPU" || ($unordered // {})->{$in_line};
		$add_prerequisite->($in_device, $out_device);
	}

	my @units = grep { !$wrappers->{$_} } @names;
	my (@order, %placed);
	while (@order < @units) {
		my ($next) = grep {
			my $name = $_;
			!$placed{$name} && !grep { !$placed{$_} } keys %{$prerequisites{$name} // {}}
		} @units;
		die "$cpu.cfg: clock dependencies between modules form a cycle" if !defined($next);
		$placed{$next} = 1;
		push @order, $next;
	}
	return map { my $name = $_; ($name, grep { ($wrappers->{$_} // "") eq $name } @names) } @order;
}

1;
