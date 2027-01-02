part of 'auth_bloc.dart';

abstract class AuthEvent extends Equatable {
  const AuthEvent();

  @override
  List<Object?> get props => [];
}

class AuthSignInRequested extends AuthEvent {
  final String email;
  final String password;

  const AuthSignInRequested({required this.email, required this.password});

  @override
  List<Object?> get props => [email, password];
}

class AuthSignUpRequested extends AuthEvent {
  final String email;
  final String password;
  final String fullName;

  const AuthSignUpRequested({
    required this.email,
    required this.password,
    required this.fullName,
  });

  @override
  List<Object?> get props => [email, password, fullName];
}

class AuthResetPasswordRequested extends AuthEvent {
  final String email;

  const AuthResetPasswordRequested({required this.email});

  @override
  List<Object?> get props => [email];
}

class AuthSignOutRequested extends AuthEvent {}

class AuthSignInCancelled extends AuthEvent {
  const AuthSignInCancelled();
}

class _AuthLateSignInCompleted extends AuthEvent {
  final int attemptId;
  final String email;

  const _AuthLateSignInCompleted({
    required this.attemptId,
    required this.email,
  });

  @override
  List<Object?> get props => [attemptId, email];
}
